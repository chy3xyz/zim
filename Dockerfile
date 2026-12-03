# Multi-stage build for the zim server.
#
# zmodu/zent are path dependencies (`../../../zig_ws/*`), so they are cloned
# outside `/app` — `/app/src/../../../zig_ws` resolves to `/zig_ws`.
#
#   docker build -t zim:latest .
#
# Both refs are release tags, not branches: a rebuild resolves the same code.

ARG ZMODU_REF=v0.43.11
ARG ZENT_REF=v0.97.6

FROM ziglang/zig:0.17.1 AS deps
ARG ZMODU_REF
ARG ZENT_REF
RUN apt-get update \
 && apt-get install -y --no-install-recommends git ca-certificates \
 && rm -rf /var/lib/apt/lists/*
RUN git clone --depth 1 --branch "${ZMODU_REF}" https://github.com/chy3xyz/zmodu /zig_ws/zigmodu \
 && git clone --depth 1 --branch "${ZENT_REF}" https://github.com/chy3xyz/zent /zig_ws/zent

FROM ziglang/zig:0.17.1 AS build
RUN apt-get update \
 && apt-get install -y --no-install-recommends \
      libpq-dev libsqlite3-dev libmariadb-dev pkg-config \
 && rm -rf /var/lib/apt/lists/*
WORKDIR /app
COPY --from=deps /zig_ws /zig_ws
COPY . /app
RUN cd src && zig build -Doptimize=ReleaseFast --prefix /out

FROM debian:bookworm-slim AS runtime
RUN apt-get update \
 && apt-get install -y --no-install-recommends \
      libpq5 libsqlite3-0 libmariadb3 ca-certificates tzdata curl \
 && rm -rf /var/lib/apt/lists/* \
 && useradd --system --uid 10001 --home /var/lib/zim zim \
 && mkdir -p /etc/zim /var/lib/zim/logs \
 && chown -R zim:zim /var/lib/zim

COPY --from=build /out/bin/zim /usr/local/bin/zim
COPY config/config.yaml /etc/zim/config.yaml

USER zim
WORKDIR /var/lib/zim
ENV ZIM_CONFIG=/etc/zim/config.yaml

EXPOSE 10000 10001

# Readiness probes PostgreSQL, not just the process. `--start-period` covers
# migrations on first boot.
HEALTHCHECK --interval=15s --timeout=3s --start-period=30s --retries=3 \
  CMD curl -fsS http://127.0.0.1:10000/ready > /dev/null || exit 1

ENTRYPOINT ["/usr/local/bin/zim"]
