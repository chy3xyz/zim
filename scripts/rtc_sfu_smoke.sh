#!/usr/bin/env bash
# RTC media-plane smoke against a fake LiveKit-style SFU.
#
#   scripts/rtc_sfu_smoke.sh
#
# Starts scripts/fake_sfu.py (Twirp call recorder + signed-webhook
# injector) and a zim configured with it as [rtc] sfu_url, then runs
# scripts/rtc_sfu_smoke.py: CreateRoom/DeleteRoom call shapes with valid
# admin grants, join access-token verification (HS256/iss/room grants),
# LiveKit-JWT and static-secret webhooks relaying to 1004/2001 on WS
# clients, and bad-signature rejection.
set -euo pipefail

cd "$(dirname "$0")/../src"
BASE=../config/config.yaml
CFG=/tmp/zim-rtc-sfu.yaml
LOG_ZIM=/tmp/zim-rtc-sfu.log
LOG_FAKE=/tmp/zim-fake-sfu.log
CALLS=/tmp/zim-fake-sfu-calls.jsonl
FAKE_PORT=18080

python3 - "$BASE" "$CFG" <<'PY'
import pathlib, sys
src, dst = sys.argv[1], sys.argv[2]
text = pathlib.Path(src).read_text()
head, tail = text.split("[rtc]", 1)
tail = tail.replace('sfu_url: ""', 'sfu_url: "http://127.0.0.1:18080"', 1)
tail = tail.replace('api_key: ""', 'api_key: "fakekey"', 1)
tail = tail.replace('api_secret: ""', 'api_secret: "fakesecret"', 1)
tail = tail.replace('webhook_secret: ""', 'webhook_secret: "whsec"', 1)
pathlib.Path(dst).write_text(head + "[rtc]" + tail)
PY

pkill -9 -f zig-out/bin/zim 2>/dev/null || true
pkill -9 -f fake_sfu.py 2>/dev/null || true
sleep 1

python3 ../scripts/fake_sfu.py "$FAKE_PORT" "$CALLS" > "$LOG_FAKE" 2>&1 &
PID_FAKE=$!
ZIM_CONFIG="$CFG" ./zig-out/bin/zim > "$LOG_ZIM" 2>&1 &
PID_ZIM=$!
cleanup() {
  kill "$PID_ZIM" "$PID_FAKE" 2>/dev/null || true
  sleep 2
  kill -9 "$PID_ZIM" "$PID_FAKE" 2>/dev/null || true
  wait "$PID_ZIM" "$PID_FAKE" 2>/dev/null || true
}
trap cleanup EXIT

for _ in $(seq 1 40); do
  if curl -sf http://127.0.0.1:10000/ready >/dev/null 2>&1; then break; fi
  sleep 0.5
done
if ! curl -sf http://127.0.0.1:10000/ready >/dev/null 2>&1; then
  echo "zim did not become ready for rtc sfu smoke"
  tail -20 "$LOG_ZIM" "$LOG_FAKE" 2>/dev/null || true
  exit 1
fi
for _ in $(seq 1 40); do
  if curl -sf "http://127.0.0.1:${FAKE_PORT}/control/calls" >/dev/null 2>&1; then break; fi
  sleep 0.5
done
if ! curl -sf "http://127.0.0.1:${FAKE_PORT}/control/calls" >/dev/null 2>&1; then
  echo "fake sfu did not come up"
  tail -10 "$LOG_FAKE" || true
  exit 1
fi

if command -v timeout >/dev/null 2>&1; then
  timeout 120 python3 ../scripts/rtc_sfu_smoke.py 10000 10001 "http://127.0.0.1:${FAKE_PORT}" "$CALLS"
else
  perl -e 'alarm shift; exec @ARGV' 120 python3 ../scripts/rtc_sfu_smoke.py 10000 10001 "http://127.0.0.1:${FAKE_PORT}" "$CALLS"
fi
