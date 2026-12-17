#!/usr/bin/env bash
# Phase 2 bus-dispatch smoke across two instances with REMOTE logic.
#
#   scripts/bus_cluster_smoke.sh
#
# Instance A (HTTP 10000 / WS 10001) terminates A's WebSocket but has
# ws_logic_node="zim-b": A's client frames travel zim_req to instance B's
# logic workers, and B's captured responses return over zim_resp_zim-a.
# Instance B (10100 / 10101) runs its own frames loopback. Both use the
# zmodu cluster bus (fanout="zmodu", shared secret, peers cross-linked).
# sdk_cluster_smoke asserts the full chain: A->B send over WS 1003 on A,
# B receives the 2001 push from B's message_sent handler.
set -euo pipefail

cd "$(dirname "$0")/../src"
BASE=../config/config.yaml
CFG_A=/tmp/zim-buscluster-a.yaml
CFG_B=/tmp/zim-buscluster-b.yaml
LOG_A=/tmp/zim-buscluster-a.log
LOG_B=/tmp/zim-buscluster-b.log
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

gen_config "$CFG_A" 10000 10001 zim-a 17000 "zim-b@127.0.0.1:17001" "zim-b"
gen_config "$CFG_B" 10100 10101 zim-b 17001 "zim-a@127.0.0.1:17000" ""

pkill -9 -f zig-out/bin/zim 2>/dev/null || true
for _ in $(seq 1 20); do
  if ! pgrep -f zig-out/bin/zim >/dev/null 2>&1; then break; fi
  sleep 0.5
done
if pgrep -f zig-out/bin/zim >/dev/null 2>&1; then
  echo "stale zim process still running; refusing to start the bus cluster smoke" >&2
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
    if curl -sf "http://127.0.0.1:${port}/ready" >/dev/null 2>&1; then return 0; fi
    sleep 0.5
  done
  echo "instance on :${port} did not become ready"
  tail -20 "$LOG_A" "$LOG_B" 2>/dev/null || true
  return 1
}
wait_ready 10000
wait_ready 10100

grep -q '"event":"ws_bus_ready"' "$LOG_A" && grep -q '"event":"ws_bus_ready"' "$LOG_B" || {
  echo "ws_bus did not come up on both instances"
  grep ws_bus "$LOG_A" "$LOG_B" || true
  exit 1
}

# A publish to a peer the bus has not registered yet (entry+outbox appear
# at dial-reservation time) fans out to nobody and vanishes, hanging the
# client — the exact race that made this smoke flake on a fast CI runner.
# Wait until each instance's peer outbox is visible in /metrics before
# sending client traffic (from then on publishes queue safely).
wait_peer() {
  local port="$1" peer="$2"
  for _ in $(seq 1 60); do
    if curl -sf "http://127.0.0.1:${port}/metrics" 2>/dev/null | grep -q "zim_ws_fanout_peer_queue_depth{peer=\"${peer}\"}"; then
      return 0
    fi
    sleep 0.5
  done
  echo "bus peer ${peer} never appeared in :${port} /metrics (outbox not registered)"
  grep -E "ws_fanout|ws_bus" "$LOG_A" "$LOG_B" | tail -10 || true
  return 1
}
wait_peer 10000 zim-b
wait_peer 10100 zim-a

# Cross-comet signaling: host on A, member on B — the captured 1004 peer
# frame must cross via zim_signal (before this follow-up it died on A).
python3 ../scripts/signal_cross_smoke.py 10000 10100 10001 10101

if command -v timeout >/dev/null 2>&1; then
  timeout 90 ./zig-out/bin/sdk_cluster_smoke 10000 10001 10100 10101
else
  perl -e 'alarm shift; exec @ARGV' 90 ./zig-out/bin/sdk_cluster_smoke 10000 10001 10100 10101
fi

# Remote-logic proof: B's workers handled frames (including A's 1003,
# which exists only as a serverMsgID assertion in the smoke output), and
# A's own workers never saw a 1003 (A has no local B... A handled only
# inline-excluded categories, i.e. none of its reqIdentifier frames).
grep -q '"event":"ws_bus_handled"' "$LOG_B" || {
  echo "instance B (logic node) handled no frames — remote dispatch did not happen"
  exit 1
}
grep '"event":"ws_bus_handled"' "$LOG_B" | grep -q '"rid":1004' || {
  echo "instance B never handled the cross-comet 1004 — signal path did not traverse the logic node"
  exit 1
}
if grep -q '"rid":1003' "$LOG_A" && grep '"event":"ws_bus_handled"' "$LOG_A" | grep -q '"rid":1003'; then
  echo "instance A handled its own 1003 locally — ws_logic_node routing broken"
  exit 1
fi
echo "BUS CLUSTER SMOKE PASS (A comet -> B logic, $(grep -c '"event":"ws_bus_handled"' "$LOG_B") frames handled on B)"
