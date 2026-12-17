#!/usr/bin/env bash
# P4 multi-comet load + graceful-drain smoke (lite validation).
#
#   scripts/comet_load_smoke.sh [users]
#
# Topology: one logic `zim` (HTTP 10000, embedded WS parked on 10011) and
# TWO standalone `zim-comet` processes (WS 10001/10002, probe HTTP
# 10200/10201), all on the authenticated zmodu bus in a full mesh.
# scripts/comet_load_smoke.py spreads N users across both comets, runs a
# logic round-trip per connection, delivers a cross-comet message, then
# SIGTERMs comet1 and asserts comet2 survivors + a reconnected refugee
# keep working. Shell-side assertions: every connection's frame reached a
# logic worker (1001 count), no panic anywhere, logic/comet2 still ready.
set -euo pipefail

cd "$(dirname "$0")/../src"
USERS="${1:-40}"
BASE=../config/config.yaml
SECRET="00112233445566778899aabbccddeeff00112233445566778899aabbccddeeff"
CFG_L=/tmp/zim-p4-logic.yaml
CFG_C1=/tmp/zim-p4-c1.yaml
CFG_C2=/tmp/zim-p4-c2.yaml
LOG_L=/tmp/zim-p4-logic.log
LOG_C1=/tmp/zim-p4-c1.log
LOG_C2=/tmp/zim-p4-c2.log
PIDFILE=/tmp/zim-p4-c1.pid

gen_config() {
  # $1 dst, $2 http, $3 ws, $4 node, $5 bus port, $6 logic_node
  python3 - "$BASE" "$1" "$2" "$3" "$4" "$5" "$6" "$SECRET" <<'PY'
import pathlib, sys
src, dst, http_port, ws_port, node, bus_port, logic, secret = sys.argv[1:9]
text = pathlib.Path(src).read_text()
text = text.replace("http_port: 10000", f"http_port: {http_port}")
text = text.replace("ws_port: 10001", f"ws_port: {ws_port}")
text = text.replace('instance_id: ""', f'instance_id: "{node}"')
text = text.replace('ws_dispatch: "inline"', 'ws_dispatch: "bus"')
if logic:
    text = text.replace('ws_logic_node: ""', f'ws_logic_node: "{logic}"')
peers = "zim-logic@127.0.0.1:17000,zim-c1@127.0.0.1:17001,zim-c2@127.0.0.1:17002"
peers = ",".join(p for p in peers.split(",") if not p.startswith(node + "@"))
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

gen_config "$CFG_L" 10000 10011 zim-logic 17000 ""
gen_config "$CFG_C1" 10200 10001 zim-c1 17001 "zim-logic"
gen_config "$CFG_C2" 10201 10002 zim-c2 17002 "zim-logic"

pkill -9 -f zig-out/bin/zim 2>/dev/null || true
for _ in $(seq 1 20); do
  if ! pgrep -f zig-out/bin/zim >/dev/null 2>&1; then break; fi
  sleep 0.5
done
if pgrep -f zig-out/bin/zim >/dev/null 2>&1; then
  echo "stale zim/zim-comet process still running; refusing to start the P4 smoke" >&2
  exit 1
fi

ZIM_CONFIG="$CFG_L" ./zig-out/bin/zim > "$LOG_L" 2>&1 &
PID_L=$!
sleep 2
ZIM_CONFIG="$CFG_C1" ./zig-out/bin/zim-comet > "$LOG_C1" 2>&1 &
PID_C1=$!
echo "$PID_C1" > "$PIDFILE"
ZIM_CONFIG="$CFG_C2" ./zig-out/bin/zim-comet > "$LOG_C2" 2>&1 &
PID_C2=$!
cleanup() {
  kill "$PID_L" "$PID_C1" "$PID_C2" 2>/dev/null || true
  # Graceful shutdown can still wedge in the bus drain (see teardown note
  # in ws_fanout_zmodu.zig) — escalate so a smoke never hangs the gate.
  sleep 5
  kill -9 "$PID_L" "$PID_C1" "$PID_C2" 2>/dev/null || true
  wait "$PID_L" "$PID_C1" "$PID_C2" 2>/dev/null || true
}
trap cleanup EXIT

wait_ready_http() {
  local port="$1" name="$2"
  for _ in $(seq 1 40); do
    if curl -sf "http://127.0.0.1:${port}/ready" >/dev/null 2>&1; then return 0; fi
    sleep 0.5
  done
  echo "${name} on :${port} did not become ready"
  tail -20 "$LOG_L" "$LOG_C1" "$LOG_C2" 2>/dev/null || true
  return 1
}
wait_ready_http 10000 logic
wait_ready_http 10200 comet1
wait_ready_http 10201 comet2

# Bus convergence: every process must hold outbox entries for its peers
# before client traffic (the Phase 108 race). Logic exposes peer series
# on its /metrics; comets expose theirs on theirs.
wait_peer() {
  local port="$1" peer="$2"
  for _ in $(seq 1 60); do
    if curl -sf "http://127.0.0.1:${port}/metrics" 2>/dev/null | grep -q "zim_ws_fanout_peer_queue_depth{peer=\"${peer}\"}"; then
      return 0
    fi
    sleep 0.5
  done
  echo "bus peer ${peer} never registered on :${port} /metrics"
  grep -E "ws_fanout|ws_bus" "$LOG_L" "$LOG_C1" "$LOG_C2" | tail -10 || true
  return 1
}
wait_peer 10000 zim-c1
wait_peer 10000 zim-c2
wait_peer 10200 zim-logic
wait_peer 10201 zim-logic
wait_peer 10200 zim-c2
wait_peer 10201 zim-c1

if command -v timeout >/dev/null 2>&1; then
  timeout 240 python3 ../scripts/comet_load_smoke.py 10000 10001 10002 "$PIDFILE" "$USERS"
else
  perl -e 'alarm shift; exec @ARGV' 240 python3 ../scripts/comet_load_smoke.py 10000 10001 10002 "$PIDFILE" "$USERS"
fi

# Post-conditions: logic handled at least one 1001 per user, nothing
# panicked anywhere, and the survivors are still ready.
handled_1001=$(grep -c '"event":"ws_bus_handled","module":"ws_bus","cid":[0-9]*,"rid":1001' "$LOG_L" || true)
echo "logic handled 1001 frames: ${handled_1001} (users=${USERS})"
[ "${handled_1001}" -ge "${USERS}" ] || { echo "logic did not handle every load frame"; exit 1; }
if grep -qi "panic" "$LOG_L" "$LOG_C1" "$LOG_C2"; then
  echo "panic found in process logs"
  grep -i "panic" "$LOG_L" "$LOG_C1" "$LOG_C2" | head -5
  exit 1
fi
curl -sf http://127.0.0.1:10000/ready >/dev/null 2>&1 || { echo "logic not ready after drain"; exit 1; }
curl -sf http://127.0.0.1:10201/ready >/dev/null 2>&1 || { echo "comet2 not ready after drain"; exit 1; }
if curl -sf http://127.0.0.1:10200/ready >/dev/null 2>&1; then
  echo "comet1 still answering after SIGTERM drain"
  exit 1
fi
echo "COMET LOAD SMOKE PASS (users=${USERS}, drain clean, survivors ready)"
