#!/usr/bin/env bash
# Restore a WAL-G base backup into a NEW data directory, then replay WAL to a
# point in time. Refuses to touch a non-empty directory without CONFIRM=yes.
#
# This is a HOST operation: it needs `wal-g` (same version as the primary) and
# a PostgreSQL 16 `pg_ctl` on the restore host. The restore never talks to the
# live primary, so it is safe to run while zim is serving traffic.
#
#   PITR_TARGET_TIME='2026-12-04 10:15:00+00' \
#     deploy/postgres/pitr/restore.sh /var/lib/postgresql/restore-drill
#
# Then start it on a scratch port:
#   sudo -u postgres pg_ctl -D /var/lib/postgresql/restore-drill \
#     -o "-p 55432 -c listen_addresses=127.0.0.1" start
#
# Environment:
#   PITR_TARGET_TIME     ISO-8601 timestamp (e.g. 2026-12-04 10:15:00+00).
#                        Empty = replay to the end of the archive (latest).
#   PITR_TARGET_LSN      alternative: stop at an LSN ("0/1A2B3C4")
#   PITR_BACKUP_NAME     wal-g backup name (default LATEST)
#   CONFIRM=yes          required when TARGET_DIR exists and is not empty
#
# WAL-G reads WALG_* / AWS_* from the environment (see env.example). If the
# primary runs in Docker, run this script in a throw-away `zim-postgres-pitr`
# container with the same WAL-G env; see docs/pitr.md.
set -euo pipefail

TARGET_DIR="${1:-${PITR_RESTORE_DIR:-}}"
if [ -z "$TARGET_DIR" ]; then
  echo "usage: $0 <empty-target-data-dir>" >&2
  echo "       PITR_TARGET_TIME='2026-12-04 10:15:00+00' $0 /var/lib/postgresql/restore" >&2
  exit 2
fi
if [ "$TARGET_DIR" = "/" ] || [ "$TARGET_DIR" = "/var/lib/postgresql" ] || [ "$TARGET_DIR" = "/var/lib/postgresql/data" ]; then
  echo "refusing to restore into $TARGET_DIR" >&2
  exit 2
fi
if [ -d "$TARGET_DIR" ] && [ -n "$(ls -A "$TARGET_DIR" 2>/dev/null || true)" ] && [ "${CONFIRM:-}" != "yes" ]; then
  echo "refusing to overwrite non-empty $TARGET_DIR (set CONFIRM=yes)" >&2
  exit 2
fi

command -v wal-g > /dev/null 2>&1 || {
  echo "[pitr] ERROR: wal-g not found on PATH" >&2
  exit 1
}
command -v pg_ctl > /dev/null 2>&1 || echo "[pitr] WARN: pg_ctl not on PATH; restore files are still usable" >&2

BACKUP_NAME="${PITR_BACKUP_NAME:-LATEST}"

say() { echo "[pitr] $*"; }

mkdir -p "$TARGET_DIR"
say "fetching base backup '$BACKUP_NAME' into $TARGET_DIR"
# wal-g backup-fetch requires an empty directory. CONFIRM=yes above is the
# only way to reach this deletion.
find "$TARGET_DIR" -mindepth 1 -maxdepth 1 -exec rm -rf {} +
wal-g backup-fetch "$TARGET_DIR" "$BACKUP_NAME"

say "configuring recovery"
cat >> "$TARGET_DIR/postgresql.auto.conf" <<'EOF'

# --- zim PITR (written by deploy/postgres/pitr/restore.sh) ---
restore_command = 'wal-g wal-fetch %f %p'
recovery_target_timeline = 'latest'
recovery_target_action = 'promote'
EOF

if [ -n "${PITR_TARGET_TIME:-}" ]; then
  say "recovery target time: $PITR_TARGET_TIME"
  printf "recovery_target_time = '%s'\n" "$PITR_TARGET_TIME" >> "$TARGET_DIR/postgresql.auto.conf"
elif [ -n "${PITR_TARGET_LSN:-}" ]; then
  say "recovery target LSN: $PITR_TARGET_LSN"
  printf "recovery_target_lsn = '%s'\n" "$PITR_TARGET_LSN" >> "$TARGET_DIR/postgresql.auto.conf"
else
  say "no target time/LSN: replaying to the end of the WAL archive"
fi

# recovery.signal is the PostgreSQL 12+ marker; standby.signal must not exist.
touch "$TARGET_DIR/recovery.signal"
rm -f "$TARGET_DIR/standby.signal"

# The postgres server user must own the restored files.
if id postgres > /dev/null 2>&1; then
  chown -R postgres:postgres "$TARGET_DIR"
fi

say "restore prepared: $TARGET_DIR"
say "start it on a scratch port, then verify before promoting:"
say "  sudo -u postgres pg_ctl -D $TARGET_DIR -o '-p 55432 -c listen_addresses=127.0.0.1' start"
say "  psql -p 55432 -d zim -c 'SELECT pg_is_in_recovery(), pg_last_wal_replay_lsn();'"
say "When satisfied, promote with: SELECT pg_promote();"
