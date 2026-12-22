#!/usr/bin/env bash
# bench_http.sh — one-command reproducible HTTP+WS benchmark of the current source.
#
# Builds zim (ReleaseFast), starts an isolated instance on alternate ports with
# a generated config (auth per-IP rate limit disabled), runs scripts/load_test.py
# against it, and tears everything down. Safe to run while another server is
# already listening on the default ports (:10000 / :10001).
#
# Usage:
#   scripts/bench_http.sh [USERS] [DURATION] [THREADS] [CONNS] [WS_RATE] [API_PORT] [WS_PORT] [MODE]
#
# Positional arguments override the environment, which overrides defaults:
#   USERS      number of load users (even, min 2)        default: 40
#   DURATION   HTTP send phase duration in seconds       default: 10
#              (name avoids bash's special SECONDS variable)
#   THREADS    HTTP sender threads                       default: USERS
#   CONNS      WebSocket connections                      default: USERS
#   WS_RATE    WebSocket handshakes per second            default: 10
#   API_PORT   HTTP port for the isolated instance        default: 10100
#   WS_PORT    WS port for the isolated instance          default: 10101
#   MODE       send phase mode: single | group            default: single
#              single = pair chat; group = all users in one group (fan-out path)
#
# Examples:
#   scripts/bench_http.sh                                 # single chat, defaults
#   MODE=group bash scripts/bench_http.sh 40 10 10 40 10  # group fan-out benchmark
#   scripts/bench_http.sh 40 10 10 40 10 10100 10101 group
#
# Environment:
#   SKIP_BUILD=1   reuse the existing src/zig-out/bin/zim binary
#   MODE=group     same as the 8th positional argument
#
# Requirements: bash, curl, python3, zig (for the build). No other deps.
# The load_test.py JSON summary is printed to stdout and saved to
# "$TMP/summary.json"; on failure the server log tail is printed and "$TMP"
# is kept for inspection.

set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

USERS="${USERS:-40}"
DURATION="${DURATION:-10}"
THREADS="${THREADS:-}"
CONNS="${CONNS:-}"
WS_RATE="${WS_RATE:-10}"
API_PORT="${API_PORT:-10100}"
WS_PORT="${WS_PORT:-10101}"
MODE="${MODE:-single}"

# Positional overrides
[ $# -ge 1 ] && USERS="$1"
[ $# -ge 2 ] && DURATION="$2"
[ $# -ge 3 ] && THREADS="$3"
[ $# -ge 4 ] && CONNS="$4"
[ $# -ge 5 ] && WS_RATE="$5"
[ $# -ge 6 ] && API_PORT="$6"
[ $# -ge 7 ] && WS_PORT="$7"
[ $# -ge 8 ] && MODE="$8"
[ "$#" -gt 8 ] && { echo "bench_http.sh: too many arguments" >&2; exit 2; }

THREADS="${THREADS:-$USERS}"
CONNS="${CONNS:-$USERS}"

usage() {
    awk 'NR > 1 && /^#/ { sub(/^# ?/, ""); print; next } NR > 1 { exit }' "$0"
}

if [ "${1:-}" = "-h" ] || [ "${1:-}" = "--help" ]; then
    usage
    exit 0
fi

die() {
    echo "bench_http.sh: $*" >&2
    exit 1
}

for v in USERS DURATION THREADS CONNS WS_RATE API_PORT WS_PORT; do
    val="${!v}"
    case "$val" in
        ''|*[!0-9.]*) die "invalid $v: '$val' (must be numeric)" ;;
    esac
done
case "$USERS" in
    *.*) die "invalid USERS: '$USERS' (must be an integer)" ;;
esac
case "$MODE" in
    single|group) ;;
    *) die "invalid MODE: '$MODE' (must be single or group)" ;;
esac
if [ "$USERS" -lt 2 ]; then
    die "USERS must be >= 2"
fi
for v in API_PORT WS_PORT; do
    val="${!v}"
    case "$val" in
        *.*) die "invalid $v: '$val' (must be an integer port)" ;;
    esac
done
if [ "$API_PORT" = "$WS_PORT" ]; then
    die "API_PORT and WS_PORT must differ (both $API_PORT)"
fi

SRC_DIR="$ROOT/src"
BIN="$SRC_DIR/zig-out/bin/zim"
CONFIG_SRC="$ROOT/config/config.yaml"
LOAD_TEST="$ROOT/scripts/load_test.py"

[ -f "$CONFIG_SRC" ] || die "missing config: $CONFIG_SRC"
[ -f "$LOAD_TEST" ] || die "missing load test: $LOAD_TEST"

TMP="$(mktemp -d "${TMPDIR:-/tmp}/zim-bench.XXXXXX")" || die "mktemp failed"
SERVER_PID=""
KEEP_TMP=0

cleanup() {
    if [ -n "$SERVER_PID" ] && kill -0 "$SERVER_PID" 2>/dev/null; then
        kill "$SERVER_PID" 2>/dev/null || true
        # Give it a moment to exit gracefully, then force.
        for _ in 1 2 3 4 5 6 7 8 9 10; do
            kill -0 "$SERVER_PID" 2>/dev/null || break
            sleep 0.2
        done
        if kill -0 "$SERVER_PID" 2>/dev/null; then
            kill -9 "$SERVER_PID" 2>/dev/null || true
        fi
    fi
    if [ -n "$SERVER_PID" ]; then
        wait "$SERVER_PID" 2>/dev/null || true
        SERVER_PID=""
    fi
    if [ "$KEEP_TMP" -eq 0 ]; then
        rm -rf "$TMP"
    fi
}
trap cleanup EXIT
trap 'cleanup; exit 130' INT
trap 'cleanup; exit 143' TERM

# ── Build ─────────────────────────────────────────────────────────────────
if [ "${SKIP_BUILD:-0}" != "1" ]; then
    echo "bench_http.sh: building ReleaseFast (src/zig-out/bin/zim)..." >&2
    (cd "$SRC_DIR" && zig build -Doptimize=ReleaseFast) >&2 \
        || die "zig build -Doptimize=ReleaseFast failed"
fi
[ -x "$BIN" ] || die "server binary missing or not executable: $BIN (run without SKIP_BUILD=1)"

# ── Generate isolated config ──────────────────────────────────────────────
GEN_CONFIG="$TMP/config.yaml"
python3 - "$CONFIG_SRC" "$GEN_CONFIG" "$API_PORT" "$WS_PORT" <<'PY' || die "config transform failed"
import re
import sys

src, dst, api_port, ws_port = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4]
api_port = int(api_port)
ws_port = int(ws_port)

with open(src, "r", encoding="utf-8") as f:
    lines = f.read().splitlines()

out = []
section = ""
seen = {"http_port": False, "ws_port": False, "ip_rate_limit": False}

def emit(line):
    out.append(line)

for raw in lines:
    stripped = raw.strip()
    if stripped.startswith("[") and stripped.endswith("]"):
        section = stripped[1:-1].strip().lower()
        emit(raw)
        continue
    key = None
    if ":" in stripped and not stripped.startswith("#"):
        key = stripped.split(":", 1)[0].strip()

    if section == "gateway" and key == "http_port":
        emit(f"http_port: {api_port}")
        seen["http_port"] = True
        continue
    if section == "gateway" and key == "ws_port":
        emit(f"ws_port: {ws_port}")
        seen["ws_port"] = True
        continue
    if section == "gateway" and key == "instance_id":
        emit('instance_id: ""')
        continue
    if section == "auth" and key == "ip_rate_limit":
        emit("ip_rate_limit: 0")
        seen["ip_rate_limit"] = True
        continue
    if section == "log" and key == "file":
        emit('file: ""')
        continue
    emit(raw)

# Append any missing keys into the right section.
def append_to_section(name, line):
    # Insert at end of section (before next section header) or EOF.
    sec_re = re.compile(r"^\s*\[([^\]]+)\]\s*$")
    start = None
    for i, l in enumerate(out):
        m = sec_re.match(l)
        if m and m.group(1).strip().lower() == name:
            start = i + 1
            break
    if start is None:
        if out and out[-1].strip():
            out.append("")
        out.append(f"[{name}]")
        out.append(line)
        return
    end = len(out)
    for i in range(start, len(out)):
        if sec_re.match(out[i]):
            end = i
            break
    insert_at = end
    while insert_at > start and out[insert_at - 1].strip() == "":
        insert_at -= 1
    out.insert(insert_at, line)

if not seen["http_port"]:
    append_to_section("gateway", f"http_port: {api_port}")
if not seen["ws_port"]:
    append_to_section("gateway", f"ws_port: {ws_port}")
if not seen["ip_rate_limit"]:
    append_to_section("auth", "ip_rate_limit: 0")

with open(dst, "w", encoding="utf-8") as f:
    f.write("\n".join(out) + "\n")
PY

# Verify the transformed config loudly (never silently benchmark the wrong ports).
grep -Eq "^[[:space:]]*http_port:[[:space:]]*${API_PORT}[[:space:]]*$" "$GEN_CONFIG" \
    || die "transformed config missing http_port: $API_PORT"
grep -Eq "^[[:space:]]*ws_port:[[:space:]]*${WS_PORT}[[:space:]]*$" "$GEN_CONFIG" \
    || die "transformed config missing ws_port: $WS_PORT"
grep -Eq "^[[:space:]]*ip_rate_limit:[[:space:]]*0[[:space:]]*$" "$GEN_CONFIG" \
    || die "transformed config missing ip_rate_limit: 0"

# ── Start isolated server ─────────────────────────────────────────────────
SERVER_LOG="$TMP/server.log"
ZIM_CONFIG="$GEN_CONFIG" "$BIN" > "$SERVER_LOG" 2>&1 &
SERVER_PID=$!

HEALTH_URL="http://127.0.0.1:${API_PORT}/health"
ready=0
for _ in $(seq 1 150); do
    if ! kill -0 "$SERVER_PID" 2>/dev/null; then
        break
    fi
    if curl -fsS --max-time 1 "$HEALTH_URL" >/dev/null 2>&1; then
        ready=1
        break
    fi
    sleep 0.2
done

if [ "$ready" -ne 1 ]; then
    echo "bench_http.sh: server failed to become healthy at $HEALTH_URL" >&2
    if kill -0 "$SERVER_PID" 2>/dev/null; then
        echo "bench_http.sh: server still running but /health did not answer within 30s" >&2
    else
        echo "bench_http.sh: server exited prematurely" >&2
    fi
    if [ -s "$SERVER_LOG" ]; then
        echo "----- last 40 lines of $SERVER_LOG -----" >&2
        tail -n 40 "$SERVER_LOG" >&2
        echo "----------------------------------------" >&2
    fi
    KEEP_TMP=1
    echo "bench_http.sh: temp dir kept for inspection: $TMP" >&2
    exit 1
fi

# ── Run load test ─────────────────────────────────────────────────────────
SUMMARY="$TMP/summary.json"
set -o pipefail
python3 "$LOAD_TEST" \
    --api "$API_PORT" \
    --ws "$WS_PORT" \
    --users "$USERS" \
    --seconds "$DURATION" \
    --threads "$THREADS" \
    --conns "$CONNS" \
    --ws-rate "$WS_RATE" \
    --mode "$MODE" \
    | tee "$SUMMARY"
RC=${PIPESTATUS[0]}
set +o pipefail

if [ "$RC" -ne 0 ]; then
    echo "bench_http.sh: load_test.py failed (exit $RC)" >&2
    if [ -s "$SERVER_LOG" ]; then
        echo "----- last 40 lines of $SERVER_LOG -----" >&2
        tail -n 40 "$SERVER_LOG" >&2
        echo "----------------------------------------" >&2
    fi
    KEEP_TMP=1
    echo "bench_http.sh: temp dir kept for inspection: $TMP" >&2
    exit "$RC"
fi

# Stop the server before removing $TMP so cleanup is deterministic.
cleanup
trap - EXIT INT TERM
exit 0
