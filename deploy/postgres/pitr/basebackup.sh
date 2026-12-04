#!/usr/bin/env bash
# Take a WAL-G base backup and force a WAL switch so the backup has a clean
# recovery point immediately.
#
# Host mode (WAL-G installed, running as postgres):
#   PGDATA=/var/lib/postgresql/16/main \
#     deploy/postgres/pitr/basebackup.sh
#
# Docker Compose mode (postgres image built from this directory):
#   PITR_DOCKER=1 deploy/postgres/pitr/basebackup.sh
#
# Environment:
#   PGDATA                 PostgreSQL data directory (host mode; required)
#   PITR_DOCKER=1          exec inside the compose postgres service
#   PITR_SERVICE           compose service name (default postgres)
#   PITR_COMPOSE_PROJECT   compose project dir (default repo root)
#   PITR_SKIP_WAL_SWITCH=1 skip SELECT pg_switch_wal()
#   PITR_SKIP_VERIFY=1     skip `wal-g backup-list` verification
#
# WAL-G reads WALG_* / AWS_* from the environment (see env.example).
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/../../.." && pwd)"
SERVICE="${PITR_SERVICE:-postgres}"
PGDATA="${PGDATA:-/var/lib/postgresql/data}"

say() { echo "[pitr] $*"; }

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

psql_exec() {
  if [ "${PITR_DOCKER:-0}" = "1" ]; then
    docker compose \
      -f "$ROOT_DIR/docker-compose.yaml" \
      -f "$ROOT_DIR/docker-compose.pitr.yaml" \
      exec -T "$SERVICE" \
      sh -c 'psql -X -q -v ON_ERROR_STOP=1 -U "${POSTGRES_USER:-postgres}" -d "${POSTGRES_DB:-postgres}" -c "$1"' sh "$1"
  else
    if [ -n "${DATABASE_URL:-}" ]; then
      psql -X -q -v ON_ERROR_STOP=1 -d "$DATABASE_URL" -c "$1"
    else
      psql -X -q -v ON_ERROR_STOP=1 -c "$1"
    fi
  fi
}

say "base backup (wal-g backup-push) starting"
walg backup-push "$PGDATA"

if [ "${PITR_SKIP_WAL_SWITCH:-0}" != "1" ]; then
  say "switching WAL segment (bounds the recovery point)"
  psql_exec "SELECT pg_switch_wal();" > /dev/null
fi

if [ "${PITR_SKIP_VERIFY:-0}" != "1" ]; then
  say "verifying backup is listed in the repository"
  walg backup-list > /dev/null
fi

say "base backup complete"
