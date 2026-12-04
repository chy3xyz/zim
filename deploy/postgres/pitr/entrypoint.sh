#!/usr/bin/env bash
# Prepare a local WAL-G archive directory, then exec the official postgres
# entrypoint. Runs as root (the official image drops to postgres for the
# server itself).
set -euo pipefail

if [ "${WALG_FILE_PREFIX:-}" != "" ]; then
  archive_dir="${WALG_FILE_PREFIX#file://}"
  mkdir -p "$archive_dir"
  chown -R postgres:postgres "$archive_dir"
  chmod 0700 "$archive_dir"
fi

exec docker-entrypoint.sh "$@"
