#!/usr/bin/env bash
# Object storage E2E against a real RustFS (S3-compatible) container.
#
#   scripts/object_smoke.sh
#
# Starts rustfs/rustfs on :9000 (creds zim/zim-secret, matching the
# repo's local-dev object_storage config), boots zim against it, and runs
# scripts/object_smoke.py: bucket ensure (SigV4) -> auth_sign PUT ->
# access_url GET -> auth_sign GET -> DELETE -> 404. This is the first
# real-server verification of the presign path (previously only unit
# tests against the canonical-request shape existed).
#
# Skips cleanly (exit 0) when docker is unavailable — CI runners and dev
# machines with docker always execute the real thing.
set -euo pipefail

cd "$(dirname "$0")/../src"

if ! command -v docker >/dev/null 2>&1 || ! docker info >/dev/null 2>&1; then
  echo "object_smoke: docker unavailable — skipping (install docker to run the RustFS E2E)"
  exit 0
fi

NAME=zim-rustfs-smoke
docker rm -f "$NAME" >/dev/null 2>&1 || true
docker run -d --name "$NAME" -p 9000:9000 \
  -e RUSTFS_ACCESS_KEY=zim -e RUSTFS_SECRET_KEY=zim-secret \
  rustfs/rustfs:latest >/dev/null

pkill -9 -f zig-out/bin/zim 2>/dev/null || true
sleep 1
./zig-out/bin/zim > /tmp/zim-object-smoke.log 2>&1 &
ZIM_PID=$!

cleanup() {
  kill "$ZIM_PID" 2>/dev/null || true
  wait "$ZIM_PID" 2>/dev/null || true
  docker rm -f "$NAME" >/dev/null 2>&1 || true
}
trap cleanup EXIT

for _ in $(seq 1 40); do
  code=$(curl -s -o /dev/null -w '%{http_code}' http://localhost:9000/ 2>/dev/null || true)
  if [ "$code" != "000" ] && [ -n "$code" ]; then break; fi
  sleep 0.5
done
code=$(curl -s -o /dev/null -w '%{http_code}' http://localhost:9000/ 2>/dev/null || true)
if [ "$code" = "000" ] || [ -z "$code" ]; then
  echo "rustfs container did not answer on :9000"
  docker logs "$NAME" 2>&1 | tail -10 || true
  exit 1
fi

for _ in $(seq 1 40); do
  if curl -sf http://127.0.0.1:10000/ready >/dev/null 2>&1; then break; fi
  sleep 0.5
done
if ! curl -sf http://127.0.0.1:10000/ready >/dev/null 2>&1; then
  echo "zim did not become ready for object smoke"
  tail -20 /tmp/zim-object-smoke.log || true
  exit 1
fi

python3 ../scripts/object_smoke.py 10000
