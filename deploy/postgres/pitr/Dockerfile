# PostgreSQL 16 + PGMQ + WAL-G, for the optional PITR compose overlay.
#
#   docker build -t zim-postgres-pitr:16 deploy/postgres/pitr
#
# Base image: the official PGMQ build (PostgreSQL 16 + the pgmq extension) so
# the PITR overlay can be stacked with docker-compose.pgmq.yaml. The official
# image is Debian bookworm (glibc 2.36), which is new enough for the pinned
# Ubuntu 22.04 WAL-G release (built against glibc 2.35). The PGMQ image runs as
# `postgres`, so the install steps below switch to root explicitly.
#
# The WAL-G release binary is pinned; rebuilds resolve the same backup tool.
# Override WALG_VERSION only deliberately (and re-run a restore drill).
ARG PGMQ_IMAGE=ghcr.io/pgmq/pg16-pgmq
ARG PGMQ_IMAGE_TAG=v1.13.2
ARG WALG_VERSION=v3.0.5

FROM ${PGMQ_IMAGE}:${PGMQ_IMAGE_TAG}

ARG WALG_VERSION
SHELL ["/bin/bash", "-o", "pipefail", "-c"]

USER root
RUN apt-get update \
 && apt-get install -y --no-install-recommends ca-certificates curl tar \
 && rm -rf /var/lib/apt/lists/* \
 && case "$(dpkg --print-architecture)" in \
      amd64) WALG_ARCH=amd64 ;; \
      arm64) WALG_ARCH=aarch64 ;; \
      *) echo "unsupported architecture: $(dpkg --print-architecture)" >&2; exit 1 ;; \
    esac \
 && curl -fsSL \
      "https://github.com/wal-g/wal-g/releases/download/${WALG_VERSION}/wal-g-pg-ubuntu-22.04-${WALG_ARCH}.tar.gz" \
      -o /tmp/wal-g.tar.gz \
 && tar -xzf /tmp/wal-g.tar.gz -C /usr/local/bin \
 && mv "/usr/local/bin/wal-g-pg-ubuntu-22.04-${WALG_ARCH}" /usr/local/bin/wal-g \
 && chmod 0755 /usr/local/bin/wal-g \
 && rm -f /tmp/wal-g.tar.gz \
 && wal-g --version

COPY entrypoint.sh /usr/local/bin/pitr-entrypoint.sh
RUN chmod 0755 /usr/local/bin/pitr-entrypoint.sh \
  # Pre-create the local archive dir owned by postgres: a fresh Docker named
  # volume mounted here inherits this ownership, so the server can run as
  # non-root without a root-only chown step. A root-owned *bind* mount still
  # needs `chown` on the host (documented in docs/pitr.md).
  && mkdir -p /var/lib/postgresql/wal-archive \
  && chown postgres:postgres /var/lib/postgresql/wal-archive \
  && chmod 0700 /var/lib/postgresql/wal-archive

# Run as the postgres user: the official entrypoint drops privileges itself
# when started as root, but starting non-root is the hardening default and
# keeps a container escape from landing on uid 0.
USER postgres

# The wrapper only prepares the local archive directory; it then hands off to
# the official postgres entrypoint unchanged (which also runs
# /docker-entrypoint-initdb.d/*.sql on a fresh data directory, e.g. the PGMQ
# init script mounted by docker-compose.pitr.yaml).
ENTRYPOINT ["/usr/local/bin/pitr-entrypoint.sh"]
CMD ["postgres"]
