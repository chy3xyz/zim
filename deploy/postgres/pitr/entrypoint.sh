#!/usr/bin/env bash
# Prepare a local WAL-G archive directory, then exec the official postgres
# entrypoint. Runs as the image's `postgres` user; when the operator overrides
# the user back to root (legacy compose files), the ownership fix still runs.
set -euo pipefail

if [ "${WALG_FILE_PREFIX:-}" != "" ]; then
  archive_dir="${WALG_FILE_PREFIX#file://}"
  if [ "$(id -u)" = "0" ]; then
    mkdir -p "$archive_dir"
    chown -R postgres:postgres "$archive_dir"
    chmod 0700 "$archive_dir"
  else
    # The directory is pre-created/chowned in the image for the default
    # named volume. Bind mounts must be writable by this uid (host-side
    # `chown`) — fail with an explicit message instead of a cryptic initdb error.
    if [ ! -d "$archive_dir" ]; then
      mkdir -p "$archive_dir" 2>/dev/null || {
        echo "pitr: ${archive_dir} is not writable by uid $(id -u); chown it on the host" >&2
        exit 1
      }
    fi
    [ -w "$archive_dir" ] || {
      echo "pitr: ${archive_dir} is not writable by uid $(id -u); chown it on the host" >&2
      exit 1
    }
    chmod 0700 "$archive_dir" 2>/dev/null || true
  fi
fi

exec docker-entrypoint.sh "$@"
