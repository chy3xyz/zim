#!/usr/bin/env bash
# Restore a zim logical backup. Destructive: overwrites the target database.
#
#   CONFIRM=yes DATABASE_URL=postgres://zim:...@localhost:5432/zim \
#     scripts/restore.sh /var/backups/zim/zim-20261202T030000Z.dump
#
# Runbook:
#   1. stop every zim instance (systemctl stop zim / docker compose stop zim)
#   2. restore here
#   3. start, then check /ready and /health
set -euo pipefail

FILE="${1:-}"
if [ -z "$FILE" ] || [ ! -f "$FILE" ]; then
  echo "usage: $0 <backup.dump>" >&2
  exit 2
fi
if [ "${CONFIRM:-}" != "yes" ]; then
  echo "refusing to overwrite the database: set CONFIRM=yes" >&2
  exit 2
fi

if [ -f "$FILE.sha256" ]; then
  echo "[restore] verifying checksum"
  sha256sum -c "$FILE.sha256" 2>/dev/null || shasum -a 256 -c "$FILE.sha256"
fi

if [ -n "${DATABASE_URL:-}" ]; then
  CONN=(-d "$DATABASE_URL")
else
  CONN=(-h "${PGHOST:-localhost}" -p "${PGPORT:-5432}" -U "${PGUSER:-zim}" -d "${PGDATABASE:-zim}")
fi

echo "[restore] restoring $FILE"
pg_restore --clean --if-exists --no-owner --no-acl --single-transaction "${CONN[@]}" "$FILE"

echo "[restore] done — start the server and verify /ready"
