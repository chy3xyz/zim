#!/usr/bin/env bash
# Phase 3 standalone-comet smoke.
#
#   scripts/comet_smoke.sh
#
# Topology: the full `zim` binary runs as the LOGIC node (HTTP 10000, its
# embedded WS port 10011 stays unused) and the standalone `zim-comet`
# binary terminates every client WebSocket on 10001. Client frames travel
# comet -> zim_req -> logic workers -> zim_resp_<comet>; message pushes
# return through the fanout topic; presence transitions travel
# zim_presence back to the logic node's user service.
#
# Assertions beyond the protocol smokes (sdk_smoke GOB chain, ws_smoke
# text 1001, signal_smoke 1004 scoping — all pointed at the comet port):
#   * comet logs its comet role and handles ZERO frames locally,
#   * logic workers handle the frames (ws_bus_handled),
#   * the logic node sees presence transitions (user_online/user_offline
#     event handlers fired from zim_presence reports).
set -euo pipefail

cd "$(dirname "$0")/../src"
BASE=../config/config.yaml
CFG_LOGIC=/tmp/zim-comet-logic.yaml
CFG_COMET=/tmp/zim-comet-comet.yaml
LOG_LOGIC=/tmp/zim-comet-logic.log
LOG_COMET=/tmp/zim-comet-comet.log
SECRET="00112233445566778899aabbccddeeff00112233445566778899aabbccddeeff"

gen_config() {
  # $1 dst, $2 http, $3 ws, $4 node, $5 bus port, $6 peers, $7 logic_node
  python3 - "$BASE" "$1" "$2" "$3" "$4" "$5" "$6" "$7" "$SECRET" <<'PY'
import pathlib, sys
src, dst, http_port, ws_port, node, bus_port, peers, logic, secret = sys.argv[1:10]
text = pathlib.Path(src).read_text()
text = text.replace("http_port: 10000", f"http_port: {http_port}")
text = text.replace("ws_port: 10001", f"ws_port: {ws_port}")
text = text.replace('instance_id: ""', f'instance_id: "{node}"')
text = text.replace('ws_dispatch: "inline"', 'ws_dispatch: "bus"')
if logic:
    text = text.replace('ws_logic_node: ""', f'ws_logic_node: "{logic}"')
head, tail = text.split("[cluster]", 1)
tail = tail.replace('fanout: "postgres"', 'fanout: "zmodu"', 1)
tail = tail.replace('node_id: ""', f'node_id: "{node}"', 1)
tail = tail.replace("port: 17000", f"port: {bus_port}", 1)
tail = tail.replace('peers: ""', f'peers: "{peers}"', 1)
tail = tail.replace('secret: ""', f'secret: "{secret}"', 1)
tail = tail.replace("reconnect_ms: 5000", "reconnect_ms: 500", 1)
pathlib.Path(dst).write_text(head + "[cluster]" + tail)
PY
}

# Logic: HTTP 10000 (clients register/login here), embedded WS parked on
# 10011, bus 17000, logic for itself.
gen_config "$CFG_LOGIC" 10000 10011 zim-logic 17000 "zim-comet@127.0.0.1:17001" ""
# Comet: dummy HTTP port (unused), WS 10001 = the public client port the
# smokes target, bus 17001, frames routed to zim-logic.
gen_config "$CFG_COMET" 10200 10001 zim-comet 17001 "zim-logic@127.0.0.1:17000" "zim-logic"

pkill -9 -f zig-out/bin/zim 2>/dev/null || true
for _ in $(seq 1 20); do
  if ! pgrep -f zig-out/bin/zim >/dev/null 2>&1; then break; fi
  sleep 0.5
done
if pgrep -f zig-out/bin/zim >/dev/null 2>&1; then
  echo "stale zim/zim-comet process still running; refusing to start the comet smoke" >&2
  exit 1
fi

ZIM_CONFIG="$CFG_LOGIC" ./zig-out/bin/zim > "$LOG_LOGIC" 2>&1 &
PID_LOGIC=$!
# The comet dials its bus peer through the supervisor sweep; give the
# logic listener a head start so the first frames don't wait a cycle.
sleep 2
ZIM_CONFIG="$CFG_COMET" ./zig-out/bin/zim-comet > "$LOG_COMET" 2>&1 &
PID_COMET=$!
cleanup() {
  kill "$PID_LOGIC" "$PID_COMET" 2>/dev/null || true
  wait "$PID_LOGIC" "$PID_COMET" 2>/dev/null || true
}
trap cleanup EXIT

for _ in $(seq 1 40); do
  if curl -sf http://127.0.0.1:10000/ready >/dev/null 2>&1; then break; fi
  sleep 0.5
done
if ! curl -sf http://127.0.0.1:10000/ready >/dev/null 2>&1; then
  echo "logic instance did not become ready"
  tail -20 "$LOG_LOGIC" "$LOG_COMET" 2>/dev/null || true
  exit 1
fi
for _ in $(seq 1 40); do
  if grep -q '"event":"zim_comet_ready"' "$LOG_COMET" 2>/dev/null; then break; fi
  sleep 0.5
done
grep '"event":"zim_comet_ready"' "$LOG_COMET" || {
  echo "zim-comet did not come up"
  tail -20 "$LOG_COMET" || true
  exit 1
}
# HTTP probe surface: /ready must answer (bus + token DB path) on 10200.
for _ in $(seq 1 40); do
  if curl -sf http://127.0.0.1:10200/ready >/dev/null 2>&1; then break; fi
  sleep 0.5
done
curl -sf http://127.0.0.1:10200/ready >/dev/null 2>&1 || {
  echo "zim-comet /ready never answered on 10200"
  tail -20 "$LOG_COMET" || true
  exit 1
}
curl -sf http://127.0.0.1:10200/health >/dev/null 2>&1 || { echo "zim-comet /health failed"; exit 1; }
curl -sf http://127.0.0.1:10200/metrics 2>/dev/null | grep -q "^zim_ws_connections " || {
  echo "zim-comet /metrics missing zim_ws_connections series"
  exit 1
}
grep -q '"role":"comet"' "$LOG_COMET" || { echo "comet did not take the comet role"; grep ws_bus "$LOG_COMET" || true; exit 1; }
grep -q '"role":"logic"' "$LOG_LOGIC" || { echo "logic did not take the logic role"; grep ws_bus "$LOG_LOGIC" || true; exit 1; }

# Same pre-registration publish race as bus_cluster_smoke: wait until the
# logic node's bus registry holds the comet's outbox (visible in its
# /metrics) before client traffic. The comet has no HTTP surface, so the
# logic-side view is the convergence signal; sdk_smoke retries below
# absorb any residual first-contact timing.
for _ in $(seq 1 60); do
  if curl -sf http://127.0.0.1:10000/metrics 2>/dev/null | grep -q 'zim_ws_fanout_peer_queue_depth{peer="zim-comet"}'; then
    break
  fi
  sleep 0.5
done
curl -sf http://127.0.0.1:10000/metrics 2>/dev/null | grep -q 'zim_ws_fanout_peer_queue_depth{peer="zim-comet"}' || {
  echo "comet peer never appeared in logic /metrics (outbox not registered)"
  grep -E "ws_fanout|ws_bus" "$LOG_LOGIC" "$LOG_COMET" | tail -10 || true
  exit 1
}

run_bounded() {
  local secs="$1"; shift
  if command -v timeout >/dev/null 2>&1; then timeout "$secs" "$@";
  else perl -e 'alarm shift; exec @ARGV' "$secs" "$@"; fi
}

# Full protocol chain against the comet's WS port. The first attempt
# absorbs any residual bus-link convergence timing (a publish that raced
# peer registration now fails fast with 3001 instead of hanging, so a
# retry is cheap); later attempts run on a long-established link.
sdk_ok=0
for attempt in 1 2 3; do
  if run_bounded 60 ./zig-out/bin/sdk_smoke 10000 10001; then
    sdk_ok=1
    break
  fi
  echo "sdk_smoke attempt ${attempt} failed — retrying after bus convergence"
  sleep 2
done
[ "$sdk_ok" = 1 ] || { echo "sdk_smoke failed all attempts"; exit 1; }
python3 ../scripts/ws_smoke.py 10000 10001
python3 ../scripts/signal_smoke.py

# Let close-driven offline presence reports land on the logic node.
sleep 3

grep -q '"event":"ws_bus_handled"' "$LOG_LOGIC" || {
  echo "logic workers handled no frames — comet relay broken?"
  exit 1
}
if grep -q '"event":"ws_bus_handled"' "$LOG_COMET"; then
  echo "comet handled a frame locally — it must only relay"
  exit 1
fi
grep -q "User online" "$LOG_LOGIC" || {
  echo "logic never saw a presence-online report from the comet"
  exit 1
}
grep -q "User offline" "$LOG_LOGIC" || {
  echo "logic never saw a presence-offline report from the comet"
  exit 1
}
echo "COMET SMOKE PASS ($(grep -c '"event":"ws_bus_handled"' "$LOG_LOGIC") frames handled on logic, presence reports flowing)"
