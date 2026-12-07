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
The Docker overlay variant of this drill (second container, WAL-G archive
volume, published scratch port) is recorded in §12.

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
  当作字面目录名（此前默认值会导致归档全部失败）。**完整恢复演练见 §12**
  （base backup + 第二容器 + `recovery_target_time`，2026-12-07 实测通过）。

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

## 12. Docker 恢复演练（2026-12-07，WAL-G 叠加镜像）

> 目的：在完整的 Docker 叠加栈（`docker-compose.yaml` + PGMQ overlay + PITR
> overlay）上演练 §6 的流程——WAL-G 连续归档、`basebackup.sh` base backup、
> **第二个容器**按 `recovery_target_time` 恢复。主实例、恢复实例和归档卷
> 完全隔离，不触碰宿主机 PostgreSQL。
>
> 环境：macOS 15.7.7 / Docker 29.8.2（OrbStack）。镜像
> `zim-postgres-pitr:16`（`sha256:bed38aeaac3d382b9f7f2749d362ae64c4c2458f1e1195471eb4aa648f2a518b`）
> = PGMQ `pg16-pgmq:v1.13.2` + PostgreSQL 16.16 + WAL-G v3.0.5。恢复卷
> `zim_pitr_restore_pgdata`，发布端口 `127.0.0.1:55433 -> 5432`。
>
> 结论：**通过**。目标时间 `2026-12-07 14:27:42+00`（两个标记之间）：
> marker 1 存在、marker 2 不存在、`pg_is_in_recovery()=false`、timeline 2。
> 103.9 MB 数据从 `backup-fetch` 到 promote 约 30 s。

### 12.1 启动叠加栈（全新卷）

```bash
cd /Users/cborli/ws_zig/zim
# 仅演练用值；ZIM_JWT_SECRET 需 >= 32 字节，否则新版本会拒绝启动
export POSTGRES_PASSWORD=zimdrillpass
export ZIM_JWT_SECRET=drill0123456789abcdef0123456789abcdef0123456789

dc() {
  docker compose \
    -f docker-compose.yaml \
    -f docker-compose.pgmq.yaml \
    -f docker-compose.pitr.yaml "$@"
}

dc up -d --wait
dc ps
```

演练前 `docker volume ls` 中没有 `zim_*` 卷，因此 `up` 创建的都是空卷。
实际输出（健康检查通过后才返回）：

```text
NAME             IMAGE                  STATUS                    PORTS
zim-postgres-1   zim-postgres-pitr:16   Up 32 seconds (healthy)   5432/tcp
zim-zim-1        zim:local              Up 25 seconds (healthy)   0.0.0.0:10000-10001->10000-10001/tcp
```

归档与 PGMQ 自检：

```bash
dc exec -T postgres sh -c \
  'wal-g --version; psql -U zim -d zim -Atc "show archive_mode; show archive_command;"'
dc exec -T postgres psql -U zim -d zim -Atc \
  "select extversion from pg_extension where extname='pgmq';
   select queue_name from pgmq.list_queues();"
```

```text
wal-g version v3.0.5	94bf839	2025.01.10_13:14:27	PostgreSQL
on
wal-g wal-push %p
1.13.2
push_notification
offline_push
```

### 12.2 演练库与 base backup

```bash
dc exec -T postgres psql -U zim -d postgres -v ON_ERROR_STOP=1 \
  -c "DROP DATABASE IF EXISTS pitr_drill;" \
  -c "CREATE DATABASE pitr_drill;"
dc exec -T postgres psql -U zim -d pitr_drill -v ON_ERROR_STOP=1 \
  -c "CREATE TABLE markers(
        id int primary key,
        note text not null,
        created timestamptz not null default clock_timestamp());"
```

base backup 使用仓库内的 `basebackup.sh`。**本次实际命令**是在 postgres
容器内执行（`bash -s` 从 stdin 读脚本）：

```bash
dc exec -T postgres \
  env PGDATA=/var/lib/postgresql/data PGUSER=zim PGHOST=/var/run/postgresql \
  bash -s < deploy/postgres/pitr/basebackup.sh
```

```text
[pitr] base backup (wal-g backup-push) starting
INFO: ... Calling pg_start_backup()
INFO: ... Finished writing part 3.
INFO: ... Wrote backup with name base_000000010000000000000003 to storage default
[pitr] switching WAL segment (bounds the recovery point)
[pitr] verifying backup is listed in the repository
[pitr] base backup complete
```

`wal-g backup-list` 确认（base backup 停止时间 `2026-12-07T14:27:30Z`）：

```text
backup_name                   modified             wal_file_name            storage_name
base_000000010000000000000003 2026-12-07T14:27:30Z 000000010000000000000003 default
```

> **顺序说明（与任务书的差异）**：base backup 必须在 marker 1/2 **之前**。
> PostgreSQL 只能从 base backup 的起点向后重放，目标时间早于备份起点时
> 无法"倒带"——若先写两个 marker 再备份，恢复结果必然包含 marker 2。
> §12.3 因此接在 §12.2 之后。这是 PITR 的物理约束，不是脚本缺陷。

### 12.3 写入标记并强制归档 WAL

```bash
# marker 1
dc exec -T postgres psql -U zim -d pitr_drill -At -v ON_ERROR_STOP=1 \
  -c "insert into markers(id,note) values (1,'before-target')
      returning id||'|'||created;"
dc exec -T postgres psql -U zim -d postgres -At -c "select pg_switch_wal();"

# 等待 pg_stat_archiver.last_archived_wal 追上刚切换的段（...0004）
for i in $(seq 1 30); do
  last=$(dc exec -T postgres psql -U zim -d postgres -At \
    -c "select last_archived_wal from pg_stat_archiver;")
  echo "$last"
  [ "$last" = "000000010000000000000004" ] && break
  sleep 1
done

sleep 3   # 拉开两个 marker 的提交时间，留出目标时间窗口

# marker 2
dc exec -T postgres psql -U zim -d pitr_drill -At -v ON_ERROR_STOP=1 \
  -c "insert into markers(id,note) values (2,'after-target')
      returning id||'|'||created;"
dc exec -T postgres psql -U zim -d postgres -At -c "select pg_switch_wal();"

# 同样的循环等待 last_archived_wal = ...0005（把上面的 target 换掉）
```

实际时间点与归档状态：

| 事件 | 结果 |
|------|------|
| base backup 停止 | `2026-12-07 14:27:30Z`（`base_000000010000000000000003`） |
| marker 1（before-target） | `2026-12-07 14:27:40.110441+00` |
| `pg_switch_wal()` #1 | `0/4002078` → 归档 `000000010000000000000004` |
| marker 2（after-target） | `2026-12-07 14:27:44.705631+00` |
| `pg_switch_wal()` #2 | `0/5000100` → 归档 `000000010000000000000005` |
| **恢复目标时间** | **`2026-12-07 14:27:42+00`（两标记中点）** |
| `pg_stat_archiver` | `archived_count=6, failed_count=0, last_archived_wal=…0005` |

### 12.4 第二个容器恢复到目标时间

先用**同一个 PITR 镜像**准备恢复卷。`restore.sh` 会 `backup-fetch` 最新
（或指定的）base backup、写入 `restore_command = 'wal-g wal-fetch %f %p'`、
`recovery_target_action='promote'` 和 `recovery.signal`：

```bash
docker volume create zim_pitr_restore_pgdata

docker run -d --name zim-pitr-restore \
  --user root \
  --entrypoint bash \
  -e PGDATA=/var/lib/postgresql/restore \
  -e WALG_FILE_PREFIX=/var/lib/postgresql/wal-archive \
  -e PITR_TARGET_TIME='2026-12-07 14:27:42+00' \
  -v zim_pitr_restore_pgdata:/var/lib/postgresql/restore \
  -v zim_walarchive:/var/lib/postgresql/wal-archive:ro \
  -v "$PWD/deploy/postgres/pitr:/pitr:ro" \
  -p 127.0.0.1:55433:5432 \
  zim-postgres-pitr:16 \
  -c 'set -e; /pitr/restore.sh "$PGDATA"; exec docker-entrypoint.sh postgres'
```

几个不显然但必要的参数：

- `PGDATA=/var/lib/postgresql/restore`：`restore.sh` 明确拒绝恢复到
  `/var/lib/postgresql/data`；必须是独立目录。
- `--user root`：新命名卷挂到镜像里不存在的路径（`/var/lib/postgresql/restore`）
  时是 root 所有，镜像默认用户 `postgres` 无法写入。root 先执行 restore
  （脚本会 `chown -R postgres:postgres`），随后官方
  `docker-entrypoint.sh` 检测到 root 会降权到 `postgres`。
- `--entrypoint bash`：镜像自带的 `pitr-entrypoint.sh` 要求归档目录**可写**，
  而这里把 `zim_walarchive` 只读挂载（恢复实例绝不写归档）。
- 只读挂载同时防止恢复实例把新 WAL 推回同一仓库。恢复实例的
  `archive_mode` 是 `off`：主实例的 `archive_mode/archive_command` 来自
  compose 的 `command:` 参数，不在 `postgresql.conf` 里，因此不会被
  base backup 带过去。

恢复日志（关键行，UTC）：

```text
[pitr] fetching base backup 'LATEST' into /var/lib/postgresql/restore
INFO: ... LATEST backup is: 'base_000000010000000000000003'
INFO: ... Backup extraction complete.
[pitr] configuring recovery
[pitr] recovery target time: 2026-12-07 14:27:42+00
...
2026-12-07 14:29:14.341 UTC [52] LOG:  starting point-in-time recovery to 2026-12-07 14:27:42+00
2026-12-07 14:29:14.526 UTC [52] LOG:  restored log file "000000010000000000000003" from archive
2026-12-07 14:29:14.698 UTC [52] LOG:  restored log file "000000010000000000000004" from archive
2026-12-07 14:29:15.344 UTC [52] LOG:  restored log file "000000010000000000000005" from archive
2026-12-07 14:29:15.531 UTC [52] LOG:  recovery stopping before commit of transaction 800, time 2026-12-07 14:27:44.705828+00
2026-12-07 14:29:15.531 UTC [52] LOG:  last completed transaction was at log time 2026-12-07 14:27:40.110955+00
2026-12-07 14:29:16.085 UTC [52] LOG:  selected new timeline ID: 2
2026-12-07 14:29:16.284 UTC [52] LOG:  archive recovery complete
2026-12-07 14:29:16.373 UTC [1]  LOG:  database system is ready to accept connections
```

耗时（同一台机器、103.9 MB 恢复卷）：

| 阶段 | 起止（UTC） | 耗时 |
|------|-------------|------|
| `backup-fetch` + 解包 | 14:28:46.68 → 14:29:02.09 | 15.4 s |
| 数据目录 fsync + 启动恢复 | 14:29:02.30 → 14:29:14.34 | 约 12 s（其中 fsync 10.0 s） |
| WAL 重放 + promote | 14:29:14.34 → 14:29:16.37 | 2.0 s |
| **容器启动到可连接** | **14:28:46.68 → 14:29:16.37** | **约 29.7 s** |

> `pg_partman background worker ... FATAL: role "postgres" does not exist`
> 是 PGMQ 基础镜像的预加载 worker 在恢复集群里找不到 `postgres` 角色导致的，
> 每个恢复集群只出现一次，不影响 zim/PGMQ（`zim` 角色与队列均正常）。

### 12.5 验证

宿主机用 libpq 的 `psql` 直连发布的端口（容器内仍是 5432）：

```bash
export PGPASSWORD=zimdrillpass
PSQL=/usr/local/opt/libpq/bin/psql      # 任意 PostgreSQL 16 客户端均可

$PSQL "postgresql://zim@127.0.0.1:55433/pitr_drill" \
  -c "select id,note,created from markers order by id;"
$PSQL "postgresql://zim@127.0.0.1:55433/pitr_drill" -Atc "
  select 'in_recovery='||pg_is_in_recovery();
  select 'last_replay_lsn='||pg_last_wal_replay_lsn();
  select 'last_replay_ts='||coalesce(pg_last_xact_replay_timestamp()::text,'NULL');
  select 'timeline='||timeline_id from pg_control_checkpoint();"
$PSQL "postgresql://zim@127.0.0.1:55433/pitr_drill" -Atc "
  select 'marker1='||count(*) from markers where id=1;
  select 'marker2='||count(*) from markers where id=2;"
```

| 检查 | 结果 |
|------|------|
| `markers` 中 id=1 | **1 行**，`before-target` |
| `markers` 中 id=2 | **0 行** |
| `pg_is_in_recovery()` | `false`（`recovery_target_action=promote` 已提升） |
| 新 timeline | `2` |
| `pg_last_xact_replay_timestamp()` | `2026-12-07 14:27:40.110955+00`（早于目标） |
| `pg_last_wal_replay_lsn()` | `0/50000C0` |
| `SHOW recovery_target_time` | `2026-12-07 14:27:42+00` |
| `SHOW recovery_target_action` | `promote` |
| 宿主机端口 | `127.0.0.1:55433 -> 5432`，可连接 |

恢复后的 `zim` 库（本次是空栈，无业务流量）自检：
`users=1, messages=0, conversations=0, schema_migrations=21,
pgmq.list_queues()=2`——schema 与 PGMQ 队列都在，说明物理备份覆盖了
应用与扩展状态。

### 12.6 清理

```bash
docker rm -f zim-pitr-restore
docker volume rm zim_pitr_restore_pgdata
dc down -v --remove-orphans

for p in 10000 10001 55433; do
  lsof -nP -iTCP:$p -sTCP:LISTEN >/dev/null && echo "$p BUSY" || echo "$p free"
done
```

实际输出：

```text
zim-pitr-restore
zim_pitr_restore_pgdata
... zim-zim-1 / zim-postgres-1 removed
... zim_zimlogs / zim_walarchive / zim_pgdata removed
... network zim_default removed
10000 free
10001 free
55433 free
```

`docker ps -a` 无 `zim-*` 容器，`docker volume ls` 无 `zim_*` 卷。

### 12.7 本次暴露的问题与修正

1. **`basebackup.sh` 的 `PITR_DOCKER=1` 模式原先不可用**（演练中发现并修复）：
   - 容器内 `wal-g backup-push` 用 libpq 默认用户 `postgres` 连接，而 compose
     栈的角色是 `POSTGRES_USER=zim` → `FATAL: role "postgres" does not exist`。
     `psql` 分支本来就传了 `-U "$POSTGRES_USER"`，只有 WAL-G 分支缺。
   - 宿主机若导出过 `PGDATA`（例如 `/usr/local/pgsql/data`），脚本会把这个
     **宿主机路径**传给容器内的 `wal-g` → `Data directory ... is not the same
     as Postgres' one`。
   - 修正：Docker 模式下用容器环境的 `POSTGRES_USER` + 本地 socket
     （`PGHOST=/var/run/postgresql`，镜像 initdb 对 socket 是 trust），并让
     `PGDATA` 在 Docker 模式默认 `/var/lib/postgresql/data`（可用
     `PITR_PGDATA` 覆盖），不再继承宿主机 `PGDATA`。修正后
     `PITR_DOCKER=1 deploy/postgres/pitr/basebackup.sh` 实测通过，产出
     `base_000000010000000000000007`（这份备份在 marker 之后，仅用于验证
     包装脚本，不参与上面的恢复）。
2. **`restore.sh` 的目录保护是有意的**：第一次把 `PGDATA` 指到
   `/var/lib/postgresql/data` 被明确拒绝（`refusing to restore into
   /var/lib/postgresql/data`）。恢复必须用独立目录。
3. **命名卷的所有权**：挂到镜像中不存在的路径时卷是 `root:root 755`；用
   `--user root` 完成 restore，再交给官方 entrypoint 降权。若坚持用
   `postgres` 用户，需要先在一次性容器里 `chown` 该卷。
4. **`LATEST` 不一定适合演练**：`wal-g backup-list` 里可能有更晚的备份
   （本次修正脚本时又做了一份）。恢复前用 `PITR_BACKUP_NAME` 明确指定
   "marker 之前"的那份，否则 `recovery_target_time` 可能早于备份起点。
5. **未覆盖**：S3 后端、跨主机恢复、1 TB 级数据量；本次是本地文件
   归档 + 单机 Docker。生产前仍应按 §6 在备用主机用真实 bucket 复跑。
