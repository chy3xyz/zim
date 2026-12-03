#!/usr/bin/env bash
# Two-instance cross-replica smoke.
#
#   scripts/cluster_smoke.sh
#
# Starts instance A (HTTP 10000 / WS 10001) and instance B (10100 / 10101) on
# the same PostgreSQL database, then asserts that a message sent by a user on A
# reaches a receiver connected to B through the LISTEN/NOTIFY fanout.
set -euo pipefail

cd "$(dirname "$0")/../src"
BASE=../config/config.yaml
CFG_A=/tmp/zim-cluster-a.yaml
CFG_B=/tmp/zim-cluster-b.yaml
LOG_A=/tmp/zim-cluster-a.log
LOG_B=/tmp/zim-cluster-b.log

gen_config() {
  python3 - "$1" "$2" "$3" "$4" "$5" <<'PY'
import pathlib, sys
src, dst, http_port, ws_port, instance = sys.argv[1:6]
text = pathlib.Path(src).read_text()
text = text.replace("http_port: 10000", f"http_port: {http_port}")
text = text.replace("ws_port: 10001", f"ws_port: {ws_port}")
text = text.replace('instance_id: ""', f'instance_id: "{instance}"')
pathlib.Path(dst).write_text(text)
PY
}

gen_config "$BASE" "$CFG_A" 10000 10001 zim-a
gen_config "$BASE" "$CFG_B" 10100 10101 zim-b

pkill -9 -f zig-out/bin/zim 2>/dev/null || true
# SO_REUSEPORT makes a stale instance silently steal the smoke's connections.
# Wait until it is really gone, then fail loudly instead of testing the wrong
# process.
for _ in $(seq 1 20); do
  if ! pgrep -f zig-out/bin/zim >/dev/null 2>&1; then break; fi
  sleep 0.5
done
if pgrep -f zig-out/bin/zim >/dev/null 2>&1; then
  echo "stale zim process still running; refusing to start the cluster smoke" >&2
  pgrep -fl zig-out/bin/zim >&2
  exit 1
fi

ZIM_CONFIG="$CFG_A" ./zig-out/bin/zim > "$LOG_A" 2>&1 &
PID_A=$!
ZIM_CONFIG="$CFG_B" ./zig-out/bin/zim > "$LOG_B" 2>&1 &
PID_B=$!

cleanup() {
  kill "$PID_A" "$PID_B" 2>/dev/null || true
  wait "$PID_A" "$PID_B" 2>/dev/null || true
}
trap cleanup EXIT

wait_ready() {
  local port="$1"
  for _ in $(seq 1 40); do
    if curl -sf "http://127.0.0.1:${port}/ready" >/dev/null 2>&1; then
      return 0
    fi
    sleep 0.5
  done
  echo "instance on :${port} did not become ready"
  tail -20 "$LOG_A" "$LOG_B" 2>/dev/null || true
  return 1
}

wait_ready 10000
wait_ready 10100

if command -v timeout >/dev/null 2>&1; then
  timeout 90 ./zig-out/bin/sdk_cluster_smoke 10000 10001 10100 10101
else
  perl -e 'alarm shift; exec @ARGV' 90 ./zig-out/bin/sdk_cluster_smoke 10000 10001 10100 10101
fi
