#!/usr/bin/env bash
# ZIM CI gate — one command, fail-fast on any step.
#
# zmodu's `zmodu ci` expects a `src/tools` layout for fmt/deadcode, so zim
# runs its own gate: build → tests → fmt → zmodu audit/deadcode/doctor/harden.
#
# Usage: scripts/ci.sh [--zmodu /path/to/zmodu]
set -euo pipefail

# Bound long-running probes so a protocol regression fails instead of hanging.
run_bounded() {
  local secs="$1"
  shift
  if command -v timeout > /dev/null 2>&1; then
    timeout "$secs" "$@"
  else
    perl -e 'alarm shift; exec @ARGV' "$secs" "$@"
  fi
}

cd "$(dirname "$0")/../src"

# Backend must be 100% Zig + zmodu. Go is reference-only and must never become
# a build/runtime dependency again.
if find . -type f \( -name '*.go' -o -name 'go.mod' -o -name 'go.sum' \) | grep -q .; then
  echo "ERROR: Go files found in backend tree"
  find . -type f \( -name '*.go' -o -name 'go.mod' -o -name 'go.sum' \)
  exit 1
fi

ZM="${ZM:-}"
if [ -z "$ZM" ]; then
  # Prefer a locally-built zmodu (v0.15.3+ has audit/deadcode), else PATH.
  if [ -x ../.zmodu-build/bin/zmodu ]; then
    ZM=../.zmodu-build/bin/zmodu
  else
    ZM=zmodu
  fi
fi

echo "== [1/5] zig build"
zig build

echo "== [2/5] zig build test"
zig build test > /dev/null 2>&1 || { echo "test step failed"; exit 1; }

echo "== [3/5] zig fmt --check"
zig fmt --check build.zig main.zig core.zig tests.zig zent_db.zig zent_schemas.zig sdk_smoke.zig sdk_cluster_smoke.zig gob_probe.zig comet_main.zig sdk/ modules/ proto/

echo "== [4/6] zmodu audit"
"$ZM" audit .

echo "== [5/6] zmodu deadcode"
"$ZM" deadcode .

echo "== zmodu doctor"
"$ZM" doctor ..

echo "== zmodu harden (blocking=0; warnings advisory)"
"$ZM" harden ..

echo "== [6/6] smoke: boot + /health"
# Catches startup-only crashes (e.g. libpq result UAF surfaced at boot) that
# unit tests never reach. A stale instance keeps the ports SO_REUSEPORT-bound
# and silently steals smoke connections (handshake resets) — clear first.
pkill -f zig-out/bin/zim 2>/dev/null && sleep 1 || true
./zig-out/bin/zim > /tmp/zim-ci-smoke.log 2>&1 &
ZIM_PID=$!
for _ in $(seq 1 20); do
  if curl -sf http://localhost:10000/health > /dev/null 2>&1; then break; fi
  sleep 0.5
done
if ! curl -sf http://localhost:10000/health > /dev/null 2>&1; then
  echo "smoke failed — server did not become healthy"
  kill "$ZIM_PID" 2>/dev/null || true
  exit 1
fi
# WebSocket real-connection smoke: login → WS handshake → GetMaxSeq(1001)
if ! python3 ../scripts/ws_smoke.py 10000 10001 > /tmp/zim-ws-smoke.log 2>&1; then
  echo "WS smoke failed — see /tmp/zim-ws-smoke.log"
  kill "$ZIM_PID" 2>/dev/null || true
  exit 1
fi
# gzip-compressed GOB full chain (OpenIM SDK compression=gzip path)
if ! python3 ../scripts/ws_gzip_smoke.py 10000 10001 > /tmp/zim-gzip-smoke.log 2>&1; then
  echo "WS gzip GOB smoke failed — see /tmp/zim-gzip-smoke.log"
  kill "$ZIM_PID" 2>/dev/null || true
  exit 1
fi
# Zig SDK E2E: gzip GOB handshake → 1001 → 1003 send → 2001 push delivery.
# This is the Zig rewrite of the official Go SDK's transport layer.
if ! run_bounded 90 ./zig-out/bin/sdk_smoke 10000 10001 > /tmp/zim-sdk-smoke.log 2>&1; then
  echo "Zig SDK E2E smoke failed — see /tmp/zim-sdk-smoke.log"
  cat /tmp/zim-sdk-smoke.log
  kill "$ZIM_PID" 2>/dev/null || true
  exit 1
fi
# Optional 60s soak in CI (RUN_SOAK=1). Default CI stays fast; the nightly /
# release pipeline should set RUN_SOAK=1 (or run scripts/soak.sh for 24h).
if [ "${RUN_SOAK:-0}" = "1" ]; then
  echo "== [soak] short CI soak (60s)"
  if ! SOAK_SHORT=1 SOAK_PID="$ZIM_PID" \
      SOAK_USERS="${SOAK_USERS:-8}" SOAK_CONNS="${SOAK_CONNS:-30}" \
      bash ../scripts/soak.sh; then
    echo "short soak failed"
    kill "$ZIM_PID" 2>/dev/null || true
    exit 1
  fi
fi
kill "$ZIM_PID" 2>/dev/null || true
wait "$ZIM_PID" 2>/dev/null || true
if grep -q "error(SafeAllocator)" /tmp/zim-ci-smoke.log; then
  echo "Smoke memory leak detected — see /tmp/zim-ci-smoke.log"
  grep -n "error(SafeAllocator)" /tmp/zim-ci-smoke.log | head -10
  exit 1
fi

echo "== [6/6] cross-replica fanout (two instances, one PostgreSQL)"
if ! bash ../scripts/cluster_smoke.sh > /tmp/zim-cluster-smoke.log 2>&1; then
  echo "Cluster smoke failed — see /tmp/zim-cluster-smoke.log"
  tail -40 /tmp/zim-cluster-smoke.log
  exit 1
fi

echo "== [7/7] bus dispatch Phase 2 (loopback + remote logic, two instances)"
if ! bash ../scripts/bus_smoke.sh > /tmp/zim-bus-smoke.log 2>&1; then
  echo "Bus smoke failed — see /tmp/zim-bus-smoke.log"
  tail -40 /tmp/zim-bus-smoke.log
  exit 1
fi
if ! bash ../scripts/bus_cluster_smoke.sh > /tmp/zim-bus-cluster-smoke.log 2>&1; then
  echo "Bus cluster smoke failed — see /tmp/zim-bus-cluster-smoke.log"
  tail -40 /tmp/zim-bus-cluster-smoke.log
  exit 1
fi

if grep -q "error(SafeAllocator)" /tmp/zim-bus-smoke.log; then
  echo "Bus smoke memory leak detected — see /tmp/zim-bus-smoke.log"
  grep -n "error(SafeAllocator)" /tmp/zim-bus-smoke.log | head -10
  exit 1
fi

echo "== [8/8] standalone comet Phase 3 (zim-comet binary + logic zim)"
if ! bash ../scripts/comet_smoke.sh > /tmp/zim-comet-smoke.log 2>&1; then
  echo "Comet smoke failed — see /tmp/zim-comet-smoke.log"
  tail -40 /tmp/zim-comet-smoke.log
  exit 1
fi

echo "== [9/9] P4 multi-comet load + graceful drain (24 users, 2 comets)"
if ! bash ../scripts/comet_load_smoke.sh 24 > /tmp/zim-comet-load-smoke.log 2>&1; then
  echo "Comet load smoke failed — see /tmp/zim-comet-load-smoke.log"
  tail -40 /tmp/zim-comet-load-smoke.log
  exit 1
fi

echo "== [10/10] object storage E2E (RustFS container, docker-gated)"
if ! bash ../scripts/object_smoke.sh > /tmp/zim-object-smoke.log 2>&1; then
  echo "Object smoke failed — see /tmp/zim-object-smoke.log"
  tail -40 /tmp/zim-object-smoke.log
  exit 1
fi

echo "== [11/11] RTC media plane (fake SFU harness: tokens + webhook relay)"
if ! bash ../scripts/rtc_sfu_smoke.sh > /tmp/zim-rtc-sfu-smoke.log 2>&1; then
  echo "RTC SFU smoke failed — see /tmp/zim-rtc-sfu-smoke.log"
  tail -40 /tmp/zim-rtc-sfu-smoke.log
  exit 1
fi

echo "== [12/12] perf smoke (single + group, isolated)"
if ! bash ../scripts/perf_smoke.sh > /tmp/zim-perf-smoke.log 2>&1; then
  echo "Perf smoke failed — see /tmp/zim-perf-smoke.log"
  tail -40 /tmp/zim-perf-smoke.log
  exit 1
fi

echo "== CI PASS (all gates green)"
