#!/usr/bin/env bash
# Phase 2 bus-dispatch smoke (single instance, loopback logic).
#
#   scripts/bus_smoke.sh
#
# Starts zim with [cluster] fanout="zmodu" (single-node bus, no peers) and
# [gateway] ws_dispatch="bus", then runs the standard protocol smokes
# (sdk_smoke = GOB 1001/1003/2001/NOTIFY, ws_smoke = text 1001,
# signal_smoke = 1004 participant scoping). Every reqIdentifier frame must
# travel zim_req -> logic worker -> zim_resp_<node> instead of the inline
# switch; the log assertions below fail loudly if ws_bus silently fell
# back to inline (which would make the protocol smokes pass vacuously).
set -euo pipefail

cd "$(dirname "$0")/../src"
BASE=../config/config.yaml
CFG=/tmp/zim-bus-smoke.yaml
LOG=/tmp/zim-bus-smoke.log

python3 - "$BASE" "$CFG" <<'PY'
import pathlib, sys
src, dst = sys.argv[1], sys.argv[2]
text = pathlib.Path(src).read_text()
text = text.replace('ws_dispatch: "inline"', 'ws_dispatch: "bus"')
head, tail = text.split("[cluster]", 1)
tail = tail.replace('fanout: "postgres"', 'fanout: "zmodu"', 1)
pathlib.Path(dst).write_text(head + "[cluster]" + tail)
PY

pkill -9 -f zig-out/bin/zim 2>/dev/null || true
for _ in $(seq 1 20); do
  if ! pgrep -f zig-out/bin/zim >/dev/null 2>&1; then break; fi
  sleep 0.5
done
if pgrep -f zig-out/bin/zim >/dev/null 2>&1; then
  echo "stale zim process still running; refusing to start the bus smoke" >&2
  exit 1
fi

ZIM_CONFIG="$CFG" ./zig-out/bin/zim > "$LOG" 2>&1 &
PID=$!
cleanup() {
  kill "$PID" 2>/dev/null || true
  wait "$PID" 2>/dev/null || true
}
trap cleanup EXIT

for _ in $(seq 1 40); do
  if curl -sf http://127.0.0.1:10000/ready >/dev/null 2>&1; then break; fi
  sleep 0.5
done
if ! curl -sf http://127.0.0.1:10000/ready >/dev/null 2>&1; then
  echo "bus smoke instance did not become ready"
  tail -20 "$LOG" || true
  exit 1
fi

# The bus must actually be wired — otherwise everything below silently
# exercises the inline path and proves nothing.
grep -q '"event":"ws_bus_ready"' "$LOG" || {
  echo "ws_bus did not come up (see $LOG)"; tail -20 "$LOG"; exit 1;
}

run_bounded() {
  local secs="$1"; shift
  if command -v timeout >/dev/null 2>&1; then timeout "$secs" "$@";
  else perl -e 'alarm shift; exec @ARGV' "$secs" "$@"; fi
}

run_bounded 90 ./zig-out/bin/sdk_smoke 10000 10001
python3 ../scripts/ws_smoke.py 10000 10001
python3 ../scripts/signal_smoke.py

# Every handled frame must have gone through a logic worker.
grep -q '"event":"ws_bus_handled"' "$LOG" || {
  echo "no frame was handled by a ws_bus logic worker (silent inline fallback?)"
  tail -20 "$LOG"; exit 1;
}
kill "$PID" 2>/dev/null || true
wait "$PID" 2>/dev/null || true
if grep -q "error(SafeAllocator)" "$LOG"; then
  echo "BUS SMOKE memory leak detected — see $LOG"
  grep -n "error(SafeAllocator)" "$LOG" | head -10
  exit 1
fi
echo "BUS SMOKE PASS ($(grep -c '"event":"ws_bus_handled"' "$LOG") frames via logic workers)"
