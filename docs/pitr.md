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
├── Dockerfile               # PGMQ pg16 image + pinned wal-g (v3.0.5)
└── entrypoint.sh            # prepares the local archive volume (plain FS path)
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

The overlay builds the official PGMQ PostgreSQL 16 image
(`ghcr.io/pgmq/pg16-pgmq:v1.13.2`, Debian bookworm) with WAL-G and archives to
the `walarchive` volume by default, which is useful for a self-contained demo.
Using the PGMQ base keeps the `pgmq` extension available, so PITR and the
offline-push queue can run on the same database. The overlay also mounts
`deploy/postgres/pgmq/init-pgmq.sql`; on a fresh data directory it creates the
extension and the zim queues (existing data directories skip init scripts, so
run the idempotent script once — see `docker-compose.pgmq.yaml`).

The image runs as the `postgres` user (`USER postgres`); the local archive
directory is pre-created and chowned in the image so a fresh named volume
inherits the right ownership. If you replace the named volume with a host
**bind mount**, chown it on the host first (`chown -R postgres:postgres <dir>`,
mode `0700`) — the entrypoint exits with an explicit message otherwise. Running
the container as root (`--user root`) still works: the entrypoint performs the
chown itself and then hands off to the official postgres entrypoint.

Stack PITR with PGMQ by listing the PGMQ overlay first and the PITR overlay last
(the PITR file owns the final postgres `image`/`build` keys):

```bash
docker compose -f docker-compose.yaml \
  -f docker-compose.pgmq.yaml -f docker-compose.pitr.yaml up -d --build
docker compose -f docker-compose.yaml \
  -f docker-compose.pgmq.yaml -f docker-compose.pitr.yaml \
  exec postgres psql -U zim -d zim -c "SELECT pg_switch_wal();"
docker compose -f docker-compose.yaml \
  -f docker-compose.pgmq.yaml -f docker-compose.pitr.yaml \
  exec postgres wal-g backup-list
```

Order matters: compose lets the last file win for scalar keys such as `image`.
Listing PITR before PGMQ would run the plain PGMQ image (no WAL-G). The PITR
overlay's healthcheck includes `wal-g --version`, so that mistake surfaces as an
unhealthy postgres container instead of silently failing archiving. Without
PITR, `docker-compose.pgmq.yaml` on its own is unchanged.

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
- **2026-12-04 已用本地文件归档完成一次真实 PITR 演练**（base backup +
  `archive_command` + `recovery_target_time`，见 §11）。WAL-G / S3 与 1 TB
  数据量仍未演练。
- **2026-12-07：PITR 与 PGMQ 已可叠加**。PITR 镜像改为基于
  `ghcr.io/pgmq/pg16-pgmq:v1.13.2`（PostgreSQL 16 + pgmq）构建 WAL-G，并挂载
  `deploy/postgres/pgmq/init-pgmq.sql`。本机验证：镜像构建成功、
  `wal-g --version` 正常、`pgmq=1.13.2` 与 `push_notification`/`offline_push`
  队列存在、`archive_mode=on`，`pg_switch_wal()` 后
  `pg_stat_archiver.archived_count` 增长且最后归档 WAL 非空。验证时发现并修正
  默认 `WALG_FILE_PREFIX`：WAL-G v3 的 FS 后端只接受纯路径，`file:///...` 会被
  当作字面目录名（此前默认值会导致归档全部失败）。

## 11. 本地演练记录（2026-12-04，文件归档）

> 目的：在真实 PostgreSQL 上验证 base backup + WAL archive + `recovery_target_time`
> 的完整链路；不使用 Docker / WAL-G，归档到本地目录。
>
> 环境：macOS 15.7.7 / PostgreSQL 18.3（Homebrew）/ 主库数据目录
> `/private/var/folders/tt/wdyjysvx7x398_ydqw0h16mm0000gn/T/opencode/zim-pg-0.17.1`，
> 端口 5432，`zim` 数据库（演练前 users 12,880 / messages 522,429 /
> conversations 5,410）。
>
> 安全边界：不改动、不删除 `zim` 数据；标记数据放在临时库 `pitr_drill`；
> 恢复实例使用独立数据目录 `/tmp/zim_pitr_restore` + 端口 55432；主库仅做两次
> 短暂重启（启用归档、恢复原配置）。`postgresql.conf` 演练前后 SHA-256 一致。

### 11.1 启用临时归档

```bash
PGDATA=/private/var/folders/tt/wdyjysvx7x398_ydqw0h16mm0000gn/T/opencode/zim-pg-0.17.1
cp -p "$PGDATA/postgresql.conf" /tmp/zim_pitr_postgresql.conf.orig
mkdir -p /tmp/zim_wal_archive
cat >> "$PGDATA/postgresql.conf" <<'EOF'

# --- zim PITR drill (temporary; removed after the drill) ---
archive_mode = on
archive_command = 'test ! -f /tmp/zim_wal_archive/%f && cp %p /tmp/zim_wal_archive/%f'
archive_timeout = 60
track_commit_timestamp = on
EOF
pg_ctl -D "$PGDATA" -l "$PGDATA/server.log" -o "-p 5432 -h localhost" restart -w
```

校验：

```text
archive_mode = on
archive_command = test ! -f /tmp/zim_wal_archive/%f && cp %p /tmp/zim_wal_archive/%f
track_commit_timestamp = on
```

配置备份 SHA-256：
`018890bd6a3dfb60843f3bb1f8d5c7aeb3d218f64cde1555246d20913058aeb2`。

### 11.2 Base backup（scratch 库 + 在线备份）

```bash
createdb -h localhost -U n0x pitr_drill
psql -h localhost -U n0x -d pitr_drill -c \
  "CREATE TABLE markers(id int primary key, note text not null,
                        created timestamptz not null default clock_timestamp());"

pg_basebackup -h localhost -p 5432 -U n0x \
  -D /tmp/zim_pitr_restore -X stream -c fast -v
```

实际输出（`pg_basebackup` 总耗时 1.26 s）：

```text
pg_basebackup: checkpoint completed
pg_basebackup: write-ahead log start point: 0/CD000028 on timeline 1
pg_basebackup: write-ahead log end point: 0/CD0069B8
pg_basebackup: base backup completed
```

备份大小 537 MB。

### 11.3 写入标记并强制归档 WAL

```bash
# 标记 1
psql -h localhost -U n0x -d pitr_drill -Atc \
  "insert into markers(id,note) values (1,'before-target')
   returning id||'|'||created;"
psql -h localhost -U n0x -d postgres -Atc "select pg_switch_wal()"

# 标记 2（间隔约 2 s，确保恢复目标时间落在两者之间）
psql -h localhost -U n0x -d pitr_drill -Atc \
  "insert into markers(id,note) values (2,'after-target')
   returning id||'|'||created;"
psql -h localhost -U n0x -d postgres -Atc "select pg_switch_wal()"
```

实际时间点：

| 事件 | 时间 |
|------|------|
| marker 1（before-target） | `2026-12-04 15:23:06.978923+08` |
| WAL 切换 / 归档段 | `0000000100000000000000CE`、`CF`、`D0` |
| marker 2（after-target） | `2026-12-04 15:23:09.187892+08` |
| 归档统计 | `archived_count=6, failed_count=0, last_archived_wal=…D0` |
| **恢复目标时间** | **`2026-12-04 15:23:08.083407+08`（两标记中点）** |

每一步都等待 `pg_stat_archiver.last_archived_wal` 前进到刚切换的段，确保
base backup 结束点到目标时间之间的 WAL 全部可读。

### 11.4 恢复到 scratch 数据目录

```bash
cat >> /tmp/zim_pitr_restore/postgresql.conf <<'EOF'

# --- zim PITR restore drill (scratch) ---
port = 55432
listen_addresses = '127.0.0.1'
archive_mode = off
archive_command = ''
restore_command = 'cp /tmp/zim_wal_archive/%f %p'
recovery_target_time = '2026-12-04 15:23:08.083407+08'
recovery_target_action = 'promote'
EOF
touch /tmp/zim_pitr_restore/recovery.signal
pg_ctl -D /tmp/zim_pitr_restore -l /tmp/zim_pitr_restore.log start -w
```

恢复日志关键行：

```text
starting point-in-time recovery to 2026-12-04 15:23:08.083407+08
redo starts at 0/CD000028
completed backup recovery with redo LSN 0/CD000028 and end LSN 0/CD0069B8
consistent recovery state reached at 0/CD0069B8
restored log file "0000000100000000000000CE" from archive
restored log file "0000000100000000000000CF" from archive
restored log file "0000000100000000000000D0" from archive
recovery stopping before commit of transaction 1117312, time 2026-12-04 15:23:08.647226+08
redo done at 0/D0002BA0
last completed transaction was at log time 2026-12-04 15:23:07.587125+08
selected new timeline ID: 2
archive recovery complete
database system is ready to accept connections
```

### 11.5 验证

```bash
psql -h 127.0.0.1 -p 55432 -U n0x -d pitr_drill \
  -c "select id,note,created from markers order by id;"
```

| 检查 | 结果 |
|------|------|
| `markers` 中 id=1 | **1 行**（before-target） |
| `markers` 中 id=2 | **0 行** |
| `pg_is_in_recovery()` | `false`（已按 `recovery_target_action=promote` 提升） |
| 新 timeline | `2` |
| `pg_last_xact_replay_timestamp()` | `2026-12-04 15:23:07.587125+08`（早于目标） |
| `pg_last_wal_replay_lsn()` | `0/D0002BA0` |

**只有 marker 1 可见、marker 2 不存在**，证明恢复精确停在目标时间之前；
恢复日志明确显示“stopping before commit … time 15:23:08.647226”，即目标时间
之后的事务被排除。

### 11.6 清理与主库恢复

```bash
pg_ctl -D /tmp/zim_pitr_restore stop -m fast -w
dropdb -h localhost -U n0x --if-exists pitr_drill

# 先恢复配置并重启（关闭 archive_mode），再删除归档目录
cp -p /tmp/zim_pitr_postgresql.conf.orig "$PGDATA/postgresql.conf"
pg_ctl -D "$PGDATA" -l "$PGDATA/server.log" \
  -o "-p 5432 -h localhost" restart -w
rm -rf /tmp/zim_pitr_restore /tmp/zim_wal_archive
```

> 顺序很重要：本次演练首次清理时先删了 `/tmp/zim_wal_archive`，而主库此刻仍
> `archive_mode=on`，随后并发写入触发 15 次归档失败
> （`pg_stat_archiver.failed_count=15, last_failed_wal=…D1`，数据无影响）。
> 关闭归档并重启后用 `SELECT pg_stat_reset_shared('archiver');` 清零统计。
> 真实演练请按上面的顺序操作。

清理后的校验：

- `postgresql.conf` SHA-256 与演练前一致（`018890bd…`）；
- `archive_mode = off`、`track_commit_timestamp = off`、`wal_level = replica`；
- `zim` 库可读（演练期间有并发测试会话写入，计数变化与 PITR 无关）；
- 临时库 `pitr_drill` 与两个 `/tmp/zim_pitr_*` 目录全部删除。

### 11.7 观察与结论

- 本地 `archive_command` → `restore_command` 链路真实可用；
  `recovery_target_time` 能精确排除目标时间之后已提交的事务。
- 本次 `pg_basebackup` 537 MB 用时 **1.26 s**；scratch 实例从启动到 promote
  约 **0.13 s**（日志 `15:23:21.568` → `15:23:21.698`），整个演练约 30 s
  （不含人工输入）。RTO 主要由备份大小/取回带宽决定，而不是 replay。
- 关键前提：`-X stream` 的 base backup 只带备份窗口内的 WAL；**目标时间点所在
  的 WAL 段必须已经归档**。演练中用 `pg_switch_wal()` 强制切换并轮询
  `pg_stat_archiver.last_archived_wal`，避免恢复因缺段提前失败。
- 未覆盖：WAL-G / S3（无 bucket 凭据）、1 TB 级数据量、跨主机恢复。生产前
  仍需按 §6 在备用主机用 WAL-G 复跑一次，并把本节的耗时替换为实测 RTO。
