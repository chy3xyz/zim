#!/usr/bin/env bash
# Logical backup of the zim database, with verification and retention.
#
#   DATABASE_URL=postgres://zim:...@localhost:5432/zim scripts/backup.sh
#   PGHOST=localhost PGUSER=zim PGDATABASE=zim PGPASSWORD=... scripts/backup.sh
#
# Environment:
#   BACKUP_DIR      destination (default /var/backups/zim)
#   RETENTION_DAYS  delete dumps older than this (default 14)
#   S3_BUCKET       optional `aws s3 cp` destination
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

echo "[backup] done"
