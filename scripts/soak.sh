#!/usr/bin/env bash
# 24h (or CI-short) soak test for zim.
#
# One process runs scripts/load_test.py in a loop while a sampler records
# RSS / CPU / WS connections / queue depth every minute. At the end it asserts:
#   - zero HTTP + WS errors across the whole window
#   - RSS growth (last sample - first sample) below SOAK_RSS_GROWTH_MB
#   - at least one successful load iteration
#
# The backend must already be running (Debug or ReleaseFast). Point the script
# at it with SOAK_PID / SOAK_API_PORT / SOAK_WS_PORT.
#
# 24h run:
#   SOAK_PID=$(pgrep -f zig-out/bin/zim) SOAK_USERS=50 SOAK_CONNS=300 \
#     scripts/soak.sh
#
# CI short run (60s):
#   SOAK_SHORT=1 SOAK_USERS=8 SOAK_CONNS=30 scripts/soak.sh
#
# Useful environment:
#   SOAK_SECONDS        window (default 86400; SOAK_SHORT=1 -> SOAK_SHORT_SECONDS, default 60)
#   SOAK_ITER_SECONDS   load_test HTTP duration per iteration (default 30)
#   SOAK_SAMPLE_SECONDS sampler period (default 60)
#   SOAK_USERS          HTTP users (default 50; short: 8)
#   SOAK_CONNS          WS connections (default 300; short: 30)
#   SOAK_ID             stable user-set suffix (default soak-<hostname>)
#   SOAK_RSS_GROWTH_MB  allowed RSS growth across the window (default 256)
#   SOAK_MAX_P99_MS     optional p99 ceiling; 0 disables (default 0)
#   SOAK_METRICS_URL    default http://127.0.0.1:${SOAK_API_PORT:-10000}/metrics
#   SOAK_METRICS_TOKEN  bearer token when [metrics] token is configured
#   SOAK_CSV            CSV output path (default /tmp/zim-soak-<ts>.csv)
#   SOAK_JSON           summary JSON path (default next to CSV)
#   SOAK_START_SERVER=1 boot ./src/zig-out/bin/zim and stop it at exit
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SOAK_SHORT="${SOAK_SHORT:-0}"
if [ "$SOAK_SHORT" = "1" ]; then
  SOAK_SECONDS="${SOAK_SECONDS:-${SOAK_SHORT_SECONDS:-60}}"
  SOAK_USERS="${SOAK_USERS:-8}"
  SOAK_CONNS="${SOAK_CONNS:-30}"
else
  SOAK_SECONDS="${SOAK_SECONDS:-86400}"
  SOAK_USERS="${SOAK_USERS:-50}"
  SOAK_CONNS="${SOAK_CONNS:-300}"
fi
ITER_SECONDS="${SOAK_ITER_SECONDS:-30}"
SAMPLE_SECONDS="${SOAK_SAMPLE_SECONDS:-60}"
MIN_ITER_SECONDS="${SOAK_MIN_ITER_SECONDS:-5}"
RSS_LIMIT_MB="${SOAK_RSS_GROWTH_MB:-256}"
MAX_P99_MS="${SOAK_MAX_P99_MS:-0}"
API_PORT="${SOAK_API_PORT:-10000}"
WS_PORT="${SOAK_WS_PORT:-10001}"
API_HOST="${SOAK_API_HOST:-127.0.0.1}"
SOAK_ID="${SOAK_ID:-soak-$(hostname -s 2>/dev/null || hostname)}"
METRICS_URL="${SOAK_METRICS_URL:-http://${API_HOST}:${API_PORT}/metrics}"
HEALTH_URL="${SOAK_HEALTH_URL:-http://${API_HOST}:${API_PORT}/health}"
TS="$(date -u +%Y%m%dT%H%M%SZ)"
CSV="${SOAK_CSV:-/tmp/zim-soak-${TS}.csv}"
JSON_OUT="${SOAK_JSON:-${CSV%.csv}.json}"
RAW_JSONL="${CSV%.csv}.runs.jsonl"
START_SERVER_PID=""
SAMPLER_PID=""
INTERRUPTED=0
ITERATIONS=0
ITER_ERRORS=0

log() { echo "[soak] $*"; }

cleanup() {
  if [ -n "$SAMPLER_PID" ]; then
    kill "$SAMPLER_PID" 2>/dev/null || true
    wait "$SAMPLER_PID" 2>/dev/null || true
  fi
  if [ -n "$START_SERVER_PID" ]; then
    kill "$START_SERVER_PID" 2>/dev/null || true
    wait "$START_SERVER_PID" 2>/dev/null || true
  fi
  rm -f "$RAW_JSONL.tmp" 2>/dev/null || true
}
trap cleanup EXIT
trap 'INTERRUPTED=1' INT TERM

# ── backend discovery ────────────────────────────────────────────────────
if [ "${SOAK_START_SERVER:-0}" = "1" ]; then
  log "starting backend (ReleaseFast expected in src/zig-out/bin/zim)"
  (cd "$ROOT/src" && exec ./zig-out/bin/zim > /tmp/zim-soak-server.log 2>&1) &
  START_SERVER_PID=$!
fi

for _ in $(seq 1 40); do
  if curl -sf "$HEALTH_URL" > /dev/null 2>&1; then break; fi
  sleep 0.5
done
if ! curl -sf "$HEALTH_URL" > /dev/null 2>&1; then
  echo "[soak] ERROR: backend not healthy at $HEALTH_URL" >&2
  exit 2
fi

PID="${SOAK_PID:-}"
if [ -z "$PID" ]; then
  PID="$(pgrep -f "${SOAK_PROCESS_PATTERN:-zig-out/bin/zim}" | head -1 || true)"
fi
if [ -z "$PID" ]; then
  echo "[soak] ERROR: cannot find the zim process; set SOAK_PID" >&2
  exit 2
fi
if ! ps -p "$PID" > /dev/null 2>&1; then
  echo "[soak] ERROR: PID $PID is not running" >&2
  exit 2
fi
log "pid=$PID window=${SOAK_SECONDS}s iter=${ITER_SECONDS}s sample=${SAMPLE_SECONDS}s users=$SOAK_USERS conns=$SOAK_CONNS"
log "csv=$CSV"
log "metrics=$METRICS_URL"

# ── sampler ──────────────────────────────────────────────────────────────
printf 'ts,epoch_s,rss_kb,cpu_pct,ws_connections,queue_depth,messages_sent\n' > "$CSV"

sample_once() {
  local now rss cpu metrics ws qd msgs
  local -a auth=()
  [ -n "${SOAK_METRICS_TOKEN:-}" ] && auth=(-H "Authorization: Bearer ${SOAK_METRICS_TOKEN}")
  now="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  rss="$(ps -o rss= -p "$PID" 2>/dev/null | tr -d ' ' || true)"
  cpu="$(ps -o %cpu= -p "$PID" 2>/dev/null | tr -d ' ' || true)"
  metrics="$(curl -fsS --max-time 3 "${auth[@]}" "$METRICS_URL" 2>/dev/null || true)"
  ws="$(printf '%s\n' "$metrics" | awk '$1=="zim_ws_connections"{print $2; found=1} END{if(!found) print ""}')"
  qd="$(printf '%s\n' "$metrics" | awk '$1=="zim_queue_depth"{print $2; found=1} END{if(!found) print ""}')"
  msgs="$(printf '%s\n' "$metrics" | awk '$1=="zim_messages_sent_total"{print $2; found=1} END{if(!found) print ""}')"
  printf '%s,%s,%s,%s,%s,%s,%s\n' "$now" "$(date +%s)" "$rss" "$cpu" "$ws" "$qd" "$msgs" >> "$CSV"
}

sampler_loop() {
  while [ "$INTERRUPTED" -eq 0 ]; do
    sample_once
    sleep "$SAMPLE_SECONDS"
  done
}
sampler_loop &
SAMPLER_PID=$!

# ── load loop ────────────────────────────────────────────────────────────
DEADLINE=$(( $(date +%s) + SOAK_SECONDS ))
: > "$RAW_JSONL"

log "load loop started (Ctrl-C stops early and still prints a summary)"
while [ "$INTERRUPTED" -eq 0 ]; do
  NOW="$(date +%s)"
  REMAINING=$(( DEADLINE - NOW ))
  [ "$REMAINING" -lt "$MIN_ITER_SECONDS" ] && break
  RUN_SECONDS="$ITER_SECONDS"
  [ "$REMAINING" -lt "$RUN_SECONDS" ] && RUN_SECONDS="$REMAINING"
  ITERATIONS=$(( ITERATIONS + 1 ))
  log "iteration $ITERATIONS: ${RUN_SECONDS}s"
  TMP="$(mktemp "${TMPDIR:-/tmp}/zim-soak-run.XXXXXX")"
  if python3 "$ROOT/scripts/load_test.py" \
      --api "$API_PORT" --ws "$WS_PORT" \
      --users "$SOAK_USERS" --conns "$SOAK_CONNS" \
      --seconds "$RUN_SECONDS" --reuse-users --tag "$SOAK_ID" \
      > "$TMP" 2>&1; then
    cat "$TMP"
    cat "$TMP" >> "${CSV%.csv}.log"
    python3 - "$TMP" >> "$RAW_JSONL" <<'PY'
import json, sys
try:
    with open(sys.argv[1]) as fh:
        d = json.load(fh)
    print(json.dumps(d, separators=(",", ":")))
except Exception:
    print(json.dumps({"run_error": "unparseable load_test output"}))
PY
  else
    ITER_ERRORS=$(( ITER_ERRORS + 1 ))
    cat "$TMP" >&2 || true
    cat "$TMP" >> "${CSV%.csv}.log"
    echo '{"run_error":"load_test exited non-zero"}' >> "$RAW_JSONL"
  fi
  rm -f "$TMP"
done

kill "$SAMPLER_PID" 2>/dev/null || true
wait "$SAMPLER_PID" 2>/dev/null || true
SAMPLER_PID=""
# Final sample so short runs have a post-load reading.
sample_once

# ── summary + assertions ─────────────────────────────────────────────────
python3 - "$CSV" "$RAW_JSONL" "$JSON_OUT" "$ITERATIONS" "$ITER_ERRORS" \
  "$RSS_LIMIT_MB" "$MAX_P99_MS" "$SOAK_SECONDS" "$INTERRUPTED" <<'PY'
import csv, json, sys

csv_path, raw_path, out_path = sys.argv[1:4]
iterations, iter_errors = int(sys.argv[4]), int(sys.argv[5])
rss_limit_kb = int(sys.argv[6]) * 1024
max_p99 = float(sys.argv[7])
window = int(sys.argv[8])
interrupted = sys.argv[9] == "1"

http_sent = http_errors = ws_ok = ws_errors = 0
http_seconds = 0.0
p99s = []
runs = 0
for line in open(raw_path):
    line = line.strip()
    if not line:
        continue
    try:
        d = json.loads(line)
    except json.JSONDecodeError:
        iter_errors += 1
        continue
    if d.get("run_error"):
        iter_errors += 1
        continue
    runs += 1
    http = d.get("http", {})
    ws = d.get("ws", {})
    http_sent += int(http.get("sent", 0))
    http_errors += int(http.get("errors", 0))
    ws_ok += int(ws.get("ok", 0))
    ws_errors += int(ws.get("errors", 0))
    http_seconds += float(d.get("seconds", 0))
    p99s.append(float(http.get("p99_ms", 0)))

rss = []
cpu = []
ws_conns = []
queue_depth = []
messages = []
with open(csv_path) as fh:
    for row in csv.DictReader(fh):
        try:
            if row["rss_kb"]:
                rss.append(int(row["rss_kb"]))
            if row["cpu_pct"]:
                cpu.append(float(row["cpu_pct"]))
            if row["ws_connections"]:
                ws_conns.append(float(row["ws_connections"]))
            if row["queue_depth"]:
                queue_depth.append(float(row["queue_depth"]))
            if row["messages_sent"]:
                messages.append(float(row["messages_sent"]))
        except ValueError:
            pass

baseline = rss[0] if rss else 0
last = rss[-1] if rss else 0
peak = max(rss) if rss else 0
growth_kb = last - baseline
peak_growth_kb = peak - baseline
p99_max = max(p99s) if p99s else 0.0
msgs_delta = (messages[-1] - messages[0]) if len(messages) >= 2 else 0
ops_per_sec = http_sent / http_seconds if http_seconds else 0.0

failures = []
if runs == 0:
    failures.append("no successful load iteration")
if iter_errors:
    failures.append(f"{iter_errors} load iteration(s) failed")
if http_errors or ws_errors:
    failures.append(f"{http_errors} HTTP + {ws_errors} WS errors")
if not rss:
    failures.append("no RSS samples")
elif growth_kb > rss_limit_kb:
    failures.append(f"RSS growth {growth_kb/1024:.1f}MB exceeds {rss_limit_kb/1024:.0f}MB")
if max_p99 > 0 and p99_max > max_p99:
    failures.append(f"p99 {p99_max:.1f}ms exceeds SOAK_MAX_P99_MS={max_p99:.0f}")

summary = {
    "window_seconds": window,
    "interrupted": interrupted,
    "iterations": iterations,
    "successful_runs": runs,
    "load_errors": iter_errors,
    "http": {
        "sent": http_sent,
        "errors": http_errors,
        "ops_per_sec": round(ops_per_sec, 1),
        "p99_ms_max": round(p99_max, 2),
    },
    "ws": {"ok": ws_ok, "errors": ws_errors},
    "rss_kb": {
        "baseline": baseline,
        "last": last,
        "peak": peak,
        "growth": growth_kb,
        "peak_growth": peak_growth_kb,
        "limit": rss_limit_kb,
    },
    "cpu_pct": {
        "avg": round(sum(cpu) / len(cpu), 2) if cpu else None,
        "max": round(max(cpu), 2) if cpu else None,
    },
    "ws_connections": {
        "min": min(ws_conns) if ws_conns else None,
        "max": max(ws_conns) if ws_conns else None,
    },
    "queue_depth_max": max(queue_depth) if queue_depth else None,
    "messages_sent_delta": msgs_delta,
    "csv": csv_path,
    "pass": not failures,
    "failures": failures,
}
with open(out_path, "w") as fh:
    json.dump(summary, fh, indent=2)
    fh.write("\n")

print(json.dumps(summary, indent=2))
if failures:
    print("[soak] FAIL: " + "; ".join(failures), file=sys.stderr)
    sys.exit(1)
print("[soak] PASS: zero load errors, RSS growth within threshold")
PY
