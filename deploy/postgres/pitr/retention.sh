#!/usr/bin/env bash
# WAL-G retention: keep N full backups, delete older ones.
#
#   PITR_RETAIN_FULL=14 deploy/postgres/pitr/retention.sh
#
# WAL segments belonging to deleted backups are removed by WAL-G's delete
# policy. Keep an object-storage lifecycle rule as a second safety net (see
# docs/pitr.md) so a broken cron never fills the bucket.
#
# Environment:
#   PITR_RETAIN_FULL      number of full backups to keep (default 14)
#   PITR_DOCKER=1         run inside the compose postgres service
#   PITR_SERVICE          compose service name (default postgres)
#   PITR_DELETE_GARBAGE=1 also delete unreferenced WAL files (WAL-G >= 2.x)
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/../../.." && pwd)"
SERVICE="${PITR_SERVICE:-postgres}"
RETAIN="${PITR_RETAIN_FULL:-14}"

walg() {
  if [ "${PITR_DOCKER:-0}" = "1" ]; then
    docker compose \
      -f "$ROOT_DIR/docker-compose.yaml" \
      -f "$ROOT_DIR/docker-compose.pitr.yaml" \
      exec -T "$SERVICE" wal-g "$@"
  else
    command -v wal-g > /dev/null 2>&1 || {
      echo "[pitr] ERROR: wal-g not found (install it or set PITR_DOCKER=1)" >&2
      exit 1
    }
    wal-g "$@"
  fi
}

if ! [[ "$RETAIN" =~ ^[0-9]+$ ]] || [ "$RETAIN" -lt 1 ]; then
  echo "[pitr] ERROR: PITR_RETAIN_FULL must be a positive integer" >&2
  exit 2
fi

echo "[pitr] retaining $RETAIN full backups"
walg delete retain FULL "$RETAIN" --confirm

if [ "${PITR_DELETE_GARBAGE:-0}" = "1" ]; then
  echo "[pitr] deleting unreferenced WAL objects"
  walg delete garbage --confirm
fi

echo "[pitr] retention complete"
