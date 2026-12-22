#!/usr/bin/env bash
# perf_smoke.sh — repeatable low-flake CI performance/functional smoke gate.
#
# Reuses scripts/bench_http.sh to run two short isolated benchmarks against
# the already-built server binary (single chat + group fan-out), parses the
# JSON summary from scripts/load_test.py and asserts generous thresholds so
# slow CI runners do not false-fail.
#
# Usage:
#   scripts/perf_smoke.sh
#
# Environment:
#   SKIP_BUILD=1              reuse src/zig-out/bin/zim (default; required in CI)
#   SKIP_BUILD=0              build the binary if missing (bench_http may build)
#   PERF_SMOKE_PORT_BASE=10200 API port (WS port = base + 1); default 10200/10201
#
# Exit codes:
#   0  both modes passed all assertions
#   1  a benchmark run or assertion failed
#   2  server binary missing while SKIP_BUILD=1 (or build produced no binary)
#
# Requirements: bash, curl, python3 (zig only when SKIP_BUILD=0).

set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

BENCH="$ROOT/scripts/bench_http.sh"
BIN="$ROOT/src/zig-out/bin/zim"

SKIP_BUILD="${SKIP_BUILD:-1}"
PORT_BASE="${PERF_SMOKE_PORT_BASE:-10200}"

case "$PORT_BASE" in
    ''|*[!0-9]*) echo "perf_smoke.sh: invalid PERF_SMOKE_PORT_BASE: '$PORT_BASE'" >&2; exit 2 ;;
esac
API_PORT="$PORT_BASE"
WS_PORT=$((PORT_BASE + 1))

[ -f "$BENCH" ] || { echo "perf_smoke.sh: missing bench script: $BENCH" >&2; exit 2; }

# ── Binary presence ───────────────────────────────────────────────────────
if [ ! -x "$BIN" ]; then
    if [ "$SKIP_BUILD" = "1" ]; then
        echo "perf_smoke.sh: server binary missing: $BIN" >&2
        echo "perf_smoke.sh: build first (cd src && zig build), or run with SKIP_BUILD=0" >&2
        exit 2
    fi
    echo "perf_smoke.sh: server binary missing; building (SKIP_BUILD=$SKIP_BUILD)..." >&2
    if ! (cd "$ROOT/src" && zig build); then
        echo "perf_smoke.sh: zig build failed" >&2
        exit 1
    fi
    if [ ! -x "$BIN" ]; then
        echo "perf_smoke.sh: server binary still missing after build: $BIN" >&2
        exit 2
    fi
fi

# ── Temp files ────────────────────────────────────────────────────────────
SINGLE_OUT="$(mktemp "${TMPDIR:-/tmp}/zim-perf-single.XXXXXX")" || {
    echo "perf_smoke.sh: mktemp failed" >&2
    exit 1
}
GROUP_OUT="$(mktemp "${TMPDIR:-/tmp}/zim-perf-group.XXXXXX")" || {
    echo "perf_smoke.sh: mktemp failed" >&2
    rm -f "$SINGLE_OUT"
    exit 1
}

cleanup() {
    rm -f "$SINGLE_OUT" "$GROUP_OUT"
}
trap cleanup EXIT

# ── One benchmark mode + JSON assertions ──────────────────────────────────
run_mode() {
    local mode="$1" users="$2" duration="$3" threads="$4" conns="$5" ws_rate="$6"
    local out="$7" min_sent="$8" min_ws="$9"
    local rc

    echo "perf_smoke.sh: running mode=$mode (users=$users duration=${duration}s threads=$threads conns=$conns ws_rate=$ws_rate ports=$API_PORT/$WS_PORT)" >&2
    SKIP_BUILD="$SKIP_BUILD" MODE="$mode" bash "$BENCH" \
        "$users" "$duration" "$threads" "$conns" "$ws_rate" \
        "$API_PORT" "$WS_PORT" "$mode" \
        > "$out"
    rc=$?
    if [ "$rc" -ne 0 ]; then
        echo "perf_smoke.sh: bench_http.sh failed for mode=$mode (exit $rc)" >&2
        if [ -s "$out" ]; then
            echo "----- partial summary ($out) -----" >&2
            cat "$out" >&2
            echo "---------------------------------" >&2
        fi
        return "$rc"
    fi

    python3 - "$out" "$mode" "$min_sent" "$min_ws" <<'PY'
import json
import sys

path, expected, min_sent, min_ws = sys.argv[1], sys.argv[2], int(sys.argv[3]), int(sys.argv[4])
with open(path, "r", encoding="utf-8") as f:
    raw = f.read()

try:
    summary = json.loads(raw)
except Exception as exc:
    print(f"perf_smoke FAIL ({expected}): invalid JSON summary: {exc}", file=sys.stderr)
    print(raw, file=sys.stderr)
    sys.exit(1)

if not isinstance(summary, dict):
    print(f"perf_smoke FAIL ({expected}): summary is not a JSON object", file=sys.stderr)
    print(raw, file=sys.stderr)
    sys.exit(1)

http = summary.get("http") if isinstance(summary.get("http"), dict) else {}
ws = summary.get("ws") if isinstance(summary.get("ws"), dict) else {}

failures = []


def num(value):
    return isinstance(value, (int, float)) and not isinstance(value, bool)


if summary.get("mode") != expected:
    failures.append(f"mode == {expected!r} (got {summary.get('mode')!r})")

if not num(http.get("errors")) or http.get("errors") != 0:
    failures.append(f"http.errors == 0 (got {http.get('errors')!r})")

if not num(http.get("sent")) or http.get("sent") < min_sent:
    failures.append(f"http.sent >= {min_sent} (got {http.get('sent')!r})")

if not num(http.get("ops_per_sec")) or http.get("ops_per_sec") <= 0:
    failures.append(f"http.ops_per_sec > 0 (got {http.get('ops_per_sec')!r})")

if not num(ws.get("errors")) or ws.get("errors") != 0:
    failures.append(f"ws.errors == 0 (got {ws.get('errors')!r})")

if not num(ws.get("ok")) or ws.get("ok") < min_ws:
    failures.append(f"ws.ok >= {min_ws} (got {ws.get('ok')!r})")

if failures:
    print(f"perf_smoke FAIL ({expected}): assertions failed:", file=sys.stderr)
    for failure in failures:
        print(f"  - {failure}", file=sys.stderr)
    print("----- summary -----", file=sys.stderr)
    print(raw, file=sys.stderr)
    print("-------------------", file=sys.stderr)
    sys.exit(1)

print(
    f"PASS mode={expected} sent={int(http['sent'])} errors={int(http['errors'])} "
    f"ops_per_sec={http['ops_per_sec']} p99_ms={http.get('p99_ms')} ws_ok={int(ws['ok'])}"
)
PY
}

# ── Run single then group (isolated ports, sequential) ────────────────────
run_mode single 16 5 2 16 10 "$SINGLE_OUT" 20 12
rc=$?
if [ "$rc" -ne 0 ]; then
    exit "$rc"
fi

run_mode group 12 4 2 12 10 "$GROUP_OUT" 5 8
rc=$?
if [ "$rc" -ne 0 ]; then
    exit "$rc"
fi

echo "perf_smoke: PASS (single + group)"
exit 0
