#!/usr/bin/env bash
# Logical backup of the zim database, with verification and retention.
#
#   DATABASE_URL=postgres://zim:...@localhost:5432/zim scripts/backup.sh
#   PGHOST=localhost PGUSER=zim PGDATABASE=zim PGPASSWORD=... scripts/backup.sh
#   PITR=1 PGDATA=/var/lib/postgresql/16/main scripts/backup.sh   # + WAL-G
#
# Environment:
#   BACKUP_DIR      destination (default /var/backups/zim)
#   RETENTION_DAYS  delete dumps older than this (default 14)
#   S3_BUCKET       optional `aws s3 cp` destination
#   PITR=1          also take a WAL-G base backup + force a WAL switch
#                   (see deploy/postgres/pitr/ and docs/pitr.md)
#   PGDATA          data directory for PITR host mode (required with PITR=1)
#   PITR_DOCKER=1   run the WAL-G base backup inside docker compose
set -euo pipefail

BACKUP_DIR="${BACKUP_DIR:-/var/backups/zim}"
RETENTION_DAYS="${RETENTION_DAYS:-14}"
TS="$(date -u +%Y%m%dT%H%M%SZ)"
FILE="$BACKUP_DIR/zim-$TS.dump"

if [ -n "${DATABASE_URL:-}" ]; then
  CONN=(-d "$DATABASE_URL")
else
  CONN=(-h "${PGHOST:-localhost}" -p "${PGPORT:-5432}" -U "${PGUSER:-zim}" -d "${PGDATABASE:-zim}")
fi

mkdir -p "$BACKUP_DIR"

echo "[backup] dumping to $FILE"
pg_dump -Fc --no-owner --no-acl "${CONN[@]}" -f "$FILE"

# A dump that cannot be listed is not a backup. Fail loudly before rotation.
if ! pg_restore --list "$FILE" > /dev/null; then
  echo "[backup] ERROR: $FILE failed verification" >&2
  exit 1
fi

sha256sum "$FILE" > "$FILE.sha256" 2>/dev/null || shasum -a 256 "$FILE" > "$FILE.sha256"
echo "[backup] verified: $(du -h "$FILE" | cut -f1)"

if [ -n "${S3_BUCKET:-}" ]; then
  aws s3 cp "$FILE" "$S3_BUCKET/" --only-show-errors
  aws s3 cp "$FILE.sha256" "$S3_BUCKET/" --only-show-errors
  echo "[backup] uploaded to $S3_BUCKET"
fi

# Retention: keep the newest dump even if everything is older than the window.
find "$BACKUP_DIR" -name 'zim-*.dump' -type f -mtime "+$RETENTION_DAYS" -print -delete || true
find "$BACKUP_DIR" -name 'zim-*.dump.sha256' -type f -mtime "+$RETENTION_DAYS" -print -delete || true

if [ "${PITR:-0}" = "1" ]; then
  echo "[backup] PITR base backup + WAL switch"
  PITR_SCRIPT="$(cd "$(dirname "$0")/../deploy/postgres/pitr" && pwd)/basebackup.sh"
  if [ ! -x "$PITR_SCRIPT" ]; then
    echo "[backup] ERROR: $PITR_SCRIPT not found or not executable" >&2
    exit 1
  fi
  if [ "${PITR_DOCKER:-0}" != "1" ] && [ -z "${PGDATA:-}" ]; then
    echo "[backup] ERROR: PGDATA is required for host-mode PITR (or set PITR_DOCKER=1)" >&2
    exit 1
  fi
  "$PITR_SCRIPT"
  echo "[backup] PITR base backup complete"
fi

echo "[backup] done"
