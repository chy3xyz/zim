# Multi-stage build for the zim server.
#
# zmodu/zent are path dependencies (`../../../zig_ws/*`), so they are cloned
# outside `/app` — `/app/src/../../../zig_ws` resolves to `/zig_ws`.
#
#   docker build -t zim:latest .
#
# Both dependency refs are release tags, not branches: a rebuild resolves the
# same code. Zig is installed from the official tarball (the old
# `ziglang/zig` Docker Hub repository no longer publishes tags) with a
# per-architecture SHA-256 check.

ARG ZIG_VERSION=0.17.1
ARG ZIG_SHA256_AMD64=3581863e3cbcfd0fce0efc682ce7e9e93da96668a977791d356a26d2a7e9b17a
ARG ZIG_SHA256_ARM64=a1546d5646eb184437918d6635ca6b762a0e889eac09cef720ee7a1ed3fe7795

ARG ZMODU_REF=v0.43.19
ARG ZENT_REF=v0.99.1

FROM debian:12.12-slim AS deps
ARG ZMODU_REF
ARG ZENT_REF
RUN apt-get update \
 && apt-get install -y --no-install-recommends git ca-certificates \
 && rm -rf /var/lib/apt/lists/*
RUN git clone --depth 1 --branch "${ZMODU_REF}" https://github.com/chy3xyz/zmodu /zig_ws/zigmodu \
 && git clone --depth 1 --branch "${ZENT_REF}" https://github.com/chy3xyz/zent /zig_ws/zent

FROM debian:12.12-slim AS zig
ARG ZIG_VERSION
ARG ZIG_SHA256_AMD64
ARG ZIG_SHA256_ARM64
ARG TARGETARCH
RUN apt-get update \
 && apt-get install -y --no-install-recommends ca-certificates curl xz-utils \
 && rm -rf /var/lib/apt/lists/*
RUN ARCH="${TARGETARCH:-$(dpkg --print-architecture)}"; \
    case "$ARCH" in \
      amd64) ZIG_ARCH=x86_64; ZIG_SHA="${ZIG_SHA256_AMD64}" ;; \
      arm64) ZIG_ARCH=aarch64; ZIG_SHA="${ZIG_SHA256_ARM64}" ;; \
      *) echo "unsupported build architecture: $ARCH" >&2; exit 1 ;; \
    esac; \
    curl -fsSL "https://ziglang.org/download/${ZIG_VERSION}/zig-${ZIG_ARCH}-linux-${ZIG_VERSION}.tar.xz" \
      -o /tmp/zig.tar.xz; \
    echo "${ZIG_SHA}  /tmp/zig.tar.xz" | sha256sum -c -; \
    mkdir -p /opt/zig; \
    tar -xJf /tmp/zig.tar.xz -C /opt/zig --strip-components=1; \
    rm /tmp/zig.tar.xz
ENV PATH=/opt/zig:${PATH}

FROM zig AS build
RUN apt-get update \
 && apt-get install -y --no-install-recommends \
      libpq-dev libsqlite3-dev libmariadb-dev pkg-config \
 && rm -rf /var/lib/apt/lists/*
WORKDIR /app
COPY --from=deps /zig_ws /zig_ws
COPY . /app
RUN cd src && zig build -Doptimize=ReleaseFast --prefix /out

FROM debian:12.12-slim AS runtime
RUN apt-get update \
 && apt-get install -y --no-install-recommends \
      libpq5 libsqlite3-0 libmariadb3 ca-certificates tzdata curl \
 && rm -rf /var/lib/apt/lists/* \
 && useradd --system --uid 10001 --home /var/lib/zim zim \
 && mkdir -p /etc/zim /var/lib/zim/logs \
 && chown -R zim:zim /var/lib/zim

COPY --from=build /out/bin/zim /usr/local/bin/zim
# Standalone comet (Phase 3): same image, run with
# `--entrypoint /usr/local/bin/zim-comet` + a comet config (deploy/config/comet.yaml).
# Comet deployments should override HEALTHCHECK to the comet's probe port
# (http_port in comet.yaml, default 10200): `curl -fsS http://127.0.0.1:10200/ready`.
COPY --from=build /out/bin/zim-comet /usr/local/bin/zim-comet
COPY config/config.yaml /etc/zim/config.yaml
# Migrations are applied at startup from `migrations/` (cwd or ../migrations).
COPY --chown=zim:zim migrations /var/lib/zim/migrations

USER zim
WORKDIR /var/lib/zim
ENV ZIM_CONFIG=/etc/zim/config.yaml

EXPOSE 10000 10001

# Readiness probes PostgreSQL, not just the process. `--start-period` covers
# migrations on first boot.
HEALTHCHECK --interval=15s --timeout=3s --start-period=30s --retries=3 \
  CMD curl -fsS http://127.0.0.1:10000/ready > /dev/null || exit 1

ENTRYPOINT ["/usr/local/bin/zim"]
