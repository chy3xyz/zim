# Point-in-time recovery (PITR)

zim stores all durable state in PostgreSQL, so PITR is a PostgreSQL problem:
continuous WAL archiving plus periodic base backups. The package in
`deploy/postgres/pitr/` uses [WAL-G](https://github.com/wal-g/wal-g) (preferred)
and can target any S3-compatible bucket or a local/NFS archive volume.

```text
primary PostgreSQL ──archive_command──▶ WAL-G ──▶ S3 bucket / archive volume
        │                                        (WAL segments, base backups)
        └── pg_dump (daily logical) ──▶ scripts/backup.sh ──▶ object storage

restore host: backup-fetch + restore_command ──▶ replay to timestamp ──▶ verify
```

Two backup layers on purpose:

| Layer | Tool | Frequency | Purpose |
|-------|------|-----------|---------|
| Physical + WAL | WAL-G | base daily, WAL continuous | PITR, RPO ≤ 60s |
| Logical | `pg_dump -Fc` | daily | fast single-database restore, portable across majors |

## Files

```text
deploy/postgres/pitr/
├── postgresql.conf.snippet  # wal_level/archive_mode/archive_command
├── env.example              # WALG_* / AWS_* template (mode 0600)
├── basebackup.sh            # backup-push + pg_switch_wal + verify
├── restore.sh               # backup-fetch + recovery config (host)
├── retention.sh             # wal-g delete retain FULL N
├── Dockerfile               # postgres:16 + pinned wal-g (v3.0.5)
└── entrypoint.sh            # prepares a file:// archive volume
docker-compose.pitr.yaml     # compose overlay wiring the archive volume/bucket
```

## RPO / RTO targets

**RPO** is bounded by the last successfully archived WAL segment:

- `archive_timeout = 60` forces a segment switch on a quiet database, so the
  worst case is ~60s plus upload/retry time.
- A failed upload is retried by PostgreSQL until `archive_command` succeeds;
  the archiver backlog (`pg_stat_archiver`) grows instead of silently losing
  WAL. Alert on `failed_count > 0` and `last_archived_time` lag.
- Committed transactions that never reached the bucket are lost on a primary
  disk failure. Use synchronous replication if RPO=0 is required.

**RTO** is dominated by fetching the base backup and replaying WAL:

| Database size | Restore + replay (rough) | Notes |
|---------------|--------------------------|-------|
| ≤ 10 GB | 5–15 min | local SSD + same-region bucket |
| 100 GB | 20–60 min | 1 Gbps fetch, sequential replay |
| 1 TB+ | hours | parallel download (`WALG_DOWNLOAD_CONCURRENCY`), network-bound |

RTO includes DNS/LB switch and client reconnection; measure it in a drill
rather than trusting the table.

## 1. Install WAL-G

Pin the same version on the primary and the restore host. On Debian/Ubuntu:

```bash
WALG_VERSION=v3.0.5
ARCH=amd64   # arm64 hosts: aarch64
curl -fsSL -o /tmp/wal-g.tar.gz \
  "https://github.com/wal-g/wal-g/releases/download/${WALG_VERSION}/wal-g-pg-ubuntu-22.04-${ARCH}.tar.gz"
tar -xzf /tmp/wal-g.tar.gz -C /usr/local/bin
mv "/usr/local/bin/wal-g-pg-ubuntu-22.04-${ARCH}" /usr/local/bin/wal-g
chmod 0755 /usr/local/bin/wal-g
wal-g --version
```

For containers use the pinned image built from
`deploy/postgres/pitr/Dockerfile`.

## 2. Configure the bucket

Copy `deploy/postgres/pitr/env.example` to `/etc/postgresql/zim-pitr.env`,
set the bucket/prefix and credentials, then:

```bash
chown postgres:postgres /etc/postgresql/zim-pitr.env
chmod 0600 /etc/postgresql/zim-pitr.env
```

The `postgres` OS user must see this environment in the process that runs
`archive_command`. For systemd, add to the PostgreSQL unit:

```ini
EnvironmentFile=/etc/postgresql/zim-pitr.env
```

Use a dedicated bucket/prefix (e.g. `s3://zim-pitr/postgres`) with:

- versioning + object lock (ransomware/accidental delete protection),
- SSE-KMS encryption,
- a lifecycle rule that expires objects after the retention window,
- credentials limited to that prefix (`s3:PutObject/GetObject/ListBucket/DeleteObject`).

## 3. Enable archiving

Append `postgresql.conf.snippet` to the cluster config (or include it), then
restart PostgreSQL:

```bash
sudo systemctl restart postgresql
psql -c "SHOW wal_level; SHOW archive_mode; SHOW archive_command;"
```

Verify a segment is archived:

```sql
SELECT archived_count, failed_count, last_archived_wal, last_archived_time
FROM pg_stat_archiver;
```

`failed_count` must stay 0. To exercise it immediately:

```sql
SELECT pg_switch_wal();
```

## 4. Base backups

Daily (or before every migration/upgrade):

```bash
# host install: load the same env file the PostgreSQL service uses
sudo -u postgres bash -c '
  set -a; . /etc/postgresql/zim-pitr.env; set +a
  PGDATA=/var/lib/postgresql/16/main \
    /opt/zim/deploy/postgres/pitr/basebackup.sh'

# or fold it into the logical backup cron (requires PGDATA / WALG_* in the
# cron environment, e.g. source the env file first)
PITR=1 PGDATA=/var/lib/postgresql/16/main scripts/backup.sh
```

`basebackup.sh` runs `wal-g backup-push`, forces `pg_switch_wal()`, and checks
the repository with `wal-g backup-list`. Keep at least two full backups so a
corrupt latest backup is not a single point of failure.

Retention:

```bash
PITR_RETAIN_FULL=14 deploy/postgres/pitr/retention.sh
```

Example cron (UTC):

```cron
# full logical dump + physical base backup at 03:10
10 3 * * *  zim  cd /opt/zim && PITR=1 PGDATA=/var/lib/postgresql/16/main \
             BACKUP_DIR=/var/backups/zim RETENTION_DAYS=14 scripts/backup.sh
# keep 14 full WAL-G backups, Sundays at 04:00
0 4 * * 0   postgres  /opt/zim/deploy/postgres/pitr/retention.sh
```

## 5. Docker Compose overlay

The overlay builds `postgres:16` with WAL-G and archives to the `walarchive`
volume by default, which is useful for a self-contained demo:

```bash
docker compose -f docker-compose.yaml -f docker-compose.pitr.yaml up -d --build
docker compose -f docker-compose.yaml -f docker-compose.pitr.yaml \
  exec postgres psql -U zim -d zim -c "SELECT pg_switch_wal();"
docker compose -f docker-compose.yaml -f docker-compose.pitr.yaml \
  exec postgres wal-g backup-list
```

For S3, supply the WAL-G environment and explicitly clear the file prefix so
WAL-G sees exactly one storage:

```bash
WALG_FILE_PREFIX= \
WALG_S3_PREFIX=s3://zim-pitr/postgres \
AWS_REGION=eu-central-1 \
AWS_ACCESS_KEY_ID=... AWS_SECRET_ACCESS_KEY=... \
  docker compose -f docker-compose.yaml -f docker-compose.pitr.yaml up -d
```

The overlay only sets `wal_level`, `archive_mode`, `archive_command`,
`archive_timeout`, and `wal_keep_size`; change them in the overlay, not in the
base compose file.

## 6. Restore drill (required quarterly)

A backup you have not restored is a hypothesis. Run this drill against a
**scratch data directory and a scratch port**; it never touches the primary.

### 6.1 Capture a target time

```bash
TARGET="$(date -u -d '10 minutes ago' '+%Y-%m-%d %H:%M:%S+00')"   # GNU date
# macOS: TARGET="$(date -u -v-10M '+%Y-%m-%d %H:%M:%S+00')"
echo "$TARGET"
psql -d zim -c "SELECT count(*) FROM messages
  WHERE create_time <= extract(epoch FROM timestamptz '$TARGET');"
```

Record the count. Also note the current max sequence:

```sql
SELECT max(create_time) FROM messages;
```

Choose a target **after** the base backup's start time (a base backup cannot
replay backwards). `wal-g backup-list` prints the backup start/stop times; if
the target predates `LATEST`, pass the matching older backup via
`PITR_BACKUP_NAME`.

### 6.2 Restore to the target time

On the restore host (same WAL-G env; `wal-g` + PostgreSQL 16 binaries):

```bash
sudo -u postgres bash -c '
  set -a; . /etc/postgresql/zim-pitr.env; set +a
  PITR_TARGET_TIME="'"$TARGET"'" \
    /opt/zim/deploy/postgres/pitr/restore.sh /var/lib/postgresql/restore-drill'
```

This fetches the latest base backup, writes `recovery.signal`, sets
`restore_command = 'wal-g wal-fetch %f %p'`, and appends
`recovery_target_time`.

### 6.3 Start and verify

```bash
sudo -u postgres pg_ctl -D /var/lib/postgresql/restore-drill \
  -o "-p 55432 -c listen_addresses=127.0.0.1" start

psql -p 55432 -d zim <<'SQL'
SELECT pg_is_in_recovery(), pg_last_wal_replay_lsn(),
       pg_last_xact_replay_timestamp();
SELECT count(*) FROM messages
 WHERE create_time <= extract(epoch FROM timestamptz '<TARGET>');
SQL
```

Checks:

1. `pg_last_xact_replay_timestamp()` is at or just before `TARGET`.
2. The application count matches the pre-restore count (allow for replication
   delay in your comparison method).
3. Rows written **after** `TARGET` are absent:
   ```sql
   SELECT count(*) FROM messages
    WHERE create_time > extract(epoch FROM timestamptz '<TARGET>');
   -- expected 0
   ```
4. Seed integrity: users, conversations, and groups counts are non-zero and
   plausible.
5. Optional end-to-end: start a second zim instance against the scratch DB
   on alternate ports and run `scripts/ws_smoke.py`:
   ```bash
   ZIM_CONFIG=/etc/zim/restore-drill.yaml ./zig-out/bin/zim &
   python3 scripts/ws_smoke.py 11000 11001
   ```

When satisfied, promote and then stop:

```sql
SELECT pg_promote();
```

If replay fails, inspect `pg_wal`/`wal-g wal-fetch` errors; a missing segment
usually means the base backup predates the archive retention.

### 6.4 Record

Keep a drill record with: date, backup name, target time, restore duration,
replayed LSN, row counts, and any failures. The RTO estimate should be the
measured duration, not the table above.

## 7. Real disaster recovery

1. Declare the primary lost; stop every zim instance (they would fail writes).
2. Provision a replacement host with the same PostgreSQL major and WAL-G env.
3. Restore to the latest recoverable point:
   ```bash
   PITR_TARGET_TIME='2026-12-04 10:15:00+00' \
     deploy/postgres/pitr/restore.sh /var/lib/postgresql/16/main
   ```
   For a full cluster restore, the target directory must be the new `PGDATA`
   (stop PostgreSQL first; `CONFIRM=yes` if it is non-empty).
4. Start PostgreSQL, confirm `pg_is_in_recovery() = false` after promotion.
5. Point zim at the new primary (`[database] host` / `ZIM_DB_PASSWORD`).
6. Start zim; verify `/ready`, `/health`, login, send, and WS 1001.
7. Clients reconnect automatically; if the JWT secret is unchanged, existing
   tokens remain valid. If the secret rotated, force re-login.
8. Keep the failed primary offline until forensics finish; never let two
   primaries accept writes.

## 8. Monitoring and alerts

| Signal | Alert |
|--------|-------|
| `pg_stat_archiver.failed_count` | > 0 for 5 min |
| `last_archived_time` | older than 5 min under load |
| `wal-g backup-list` latest age | > 26h |
| bucket size / object count | unexpected drop |
| restore drill age | > 90 days |
| WAL directory size | growing beyond `wal_keep_size` + archive backlog |

Prometheus example using `postgres_exporter`:

```yaml
- alert: ZimWalArchiveFailing
  expr: increase(pg_stat_archiver_failed_count[10m]) > 0
  for: 5m
  labels: { severity: critical }
  annotations:
    summary: "WAL archiving is failing — PITR RPO is growing"
```

## 9. Troubleshooting

| Symptom | Cause / fix |
|---------|-------------|
| `archive_command` exits 1 | `wal-g` not on `PATH` for postgres, or env file not loaded; run it manually as `postgres` |
| `403` from S3 | credentials/prefix policy; check `AWS_ENDPOINT` and `AWS_S3_FORCE_PATH_STYLE` |
| `wal-g backup-list` empty | wrong `WALG_S3_PREFIX`/region; archive and backup must share it |
| restore stops early | `recovery_target_time` outside archived range, or missing WAL segment |
| `backup-fetch` says directory not empty | restore.sh refuses by design; use a new directory or `CONFIRM=yes` |
| archive backlog grows | upload bandwidth/latency; raise `WALG_UPLOAD_CONCURRENCY`, check bucket throttling |
| restore replay is slow | fetch is network-bound; raise `WALG_DOWNLOAD_CONCURRENCY`, use same-region bucket |

## 10. Scope and gaps

- This package was validated with shell syntax checks, Docker Compose config
  rendering, and the documented WAL-G command shapes; it has **not** been
  drilled against a real S3 bucket or a 1 TB dataset. Run §6 before relying on
  it.
- WAL-G does not replicate the bucket. Enable S3 cross-region replication if
  the bucket itself must survive a regional failure.
- PITR restores the whole cluster; restoring a single dropped table uses the
  logical `scripts/restore.sh` into a scratch database and a manual copy.
- The bucket is a second copy, not an offsite copy. Keep the logical dumps in
  a different account/region (see `docs/deployment.md` §6).
