# 24-hour soak test

`scripts/soak.sh` runs `scripts/load_test.py` in a loop against an already
running zim backend. A background sampler records RSS, CPU, WS connections and
queue depth every 60 seconds. The run passes only when:

- at least one load iteration completed,
- **zero** HTTP and WebSocket errors occurred,
- RSS growth (last sample minus the first) is below `SOAK_RSS_GROWTH_MB`,
- optionally, the worst p99 is below `SOAK_MAX_P99_MS`.

The summary is printed as JSON and written next to the CSV, so a 24h run can be
archived as a release artifact.

## Why

Unit tests and 60-second smoke runs cannot catch:

- slow allocator growth (per-request arenas, event payloads, WS registries),
- connection-pool leaks under sustained concurrency,
- file-descriptor growth (WS churn, curl subprocesses),
- PGMQ depth creeping up because the consumer is slower than the producer,
- p99 collapse after hours (lock contention, WAL growth, autovacuum).

## Preconditions

1. **ReleaseFast build** — Debug throughput is ~19x lower for login and not a
   meaningful capacity signal:
   ```bash
   cd src && zig build -Doptimize=ReleaseFast
   ```
2. **Dedicated database** — the load test creates `load_*` users and messages.
   Never point a 24h soak at production.
3. **Backend already running** with metrics enabled (default `/metrics`).
4. **PostgreSQL headroom** — `max_connections` must cover the pool + the soak's
   direct queries. Check:
   ```sql
   SELECT count(*), state FROM pg_stat_activity GROUP BY state;
   ```
5. **No stale process** — SO_REUSEPORT lets an old instance silently steal
   connections. `pkill -f zig-out/bin/zim` and confirm the port is clean.
6. **Disk** — a 24h run at ~1k msg/s writes tens of GB (messages + WAL).
   Monitor free space and the 30-day retention crontask.

## Run

```bash
# start the backend (or use systemd / docker compose)
cd src && ./zig-out/bin/zim > /tmp/zim-soak-server.log 2>&1 &
SOAK_PID=$!

# 24h default
SOAK_PID=$SOAK_PID SOAK_USERS=50 SOAK_CONNS=300 \
  SOAK_RSS_GROWTH_MB=256 scripts/soak.sh

# 60s CI mode
SOAK_SHORT=1 SOAK_USERS=8 SOAK_CONNS=30 scripts/soak.sh
```

The script can also boot the server itself (`SOAK_START_SERVER=1`), but a
separate process is preferred so a crash is visible in the server log.

### Knobs

| Variable | Default | Meaning |
|----------|---------|---------|
| `SOAK_SECONDS` | `86400` | Window; `SOAK_SHORT=1` makes it 60 |
| `SOAK_ITER_SECONDS` | `30` | HTTP load duration per loop |
| `SOAK_SAMPLE_SECONDS` | `60` | RSS/CPU sample period |
| `SOAK_USERS` | `50` (short: 8) | Users; each pair exchanges messages |
| `SOAK_CONNS` | `300` (short: 30) | Concurrent WS handshakes + 1001 |
| `SOAK_ID` | `soak-<hostname>` | Reused user-set suffix (avoids user growth) |
| `SOAK_RSS_GROWTH_MB` | `256` | Allowed RSS growth over the window |
| `SOAK_MAX_P99_MS` | `0` (off) | Optional p99 ceiling |
| `SOAK_METRICS_URL` | `http://127.0.0.1:10000/metrics` | Metrics endpoint |
| `SOAK_METRICS_TOKEN` | empty | Bearer token for `/metrics` |
| `SOAK_CSV` | `/tmp/zim-soak-<ts>.csv` | Sampler output |
| `SOAK_JSON` | next to CSV | Summary output |

`--reuse-users` in `load_test.py` logs in the same user set each iteration
(PBKDF2 login is still exercised) instead of creating thousands of accounts.

## Output

CSV columns:

```text
ts,epoch_s,rss_kb,cpu_pct,ws_connections,queue_depth,messages_sent
```

Summary JSON (excerpt):

```json
{
  "window_seconds": 86400,
  "iterations": 2880,
  "successful_runs": 2880,
  "load_errors": 0,
  "http": {"sent": 1200000, "errors": 0, "ops_per_sec": 990.0, "p99_ms_max": 61.2},
  "ws": {"ok": 864000, "errors": 0},
  "rss_kb": {"baseline": 51200, "last": 61440, "peak": 65536,
             "growth": 10240, "peak_growth": 14336, "limit": 262144},
  "cpu_pct": {"avg": 180.0, "max": 320.0},
  "ws_connections": {"min": 0, "max": 300},
  "queue_depth_max": 12,
  "messages_sent_delta": 1200000,
  "pass": true,
  "failures": []
}
```

`ws_connections` is a point-in-time gauge: the load test opens sockets near the
end of each iteration and closes them, so the sampler can legitimately record
0 between iterations. The authoritative WS success count is `ws.ok`.

The process exits non-zero on any failure, so it can gate a nightly job.

## What to watch during the 24h

| Signal | Healthy | Investigate when |
|--------|---------|------------------|
| RSS slope | flat after 2h warmup | monotonic climb > 50 MB/h |
| RSS peak | < cgroup limit with 30% headroom | OOM kill / swap |
| p99 HTTP | < 100ms ReleaseFast | > 500ms or rising over time |
| p99 WS 1001 | < 50ms | > 200ms, handshake resets |
| `zim_ws_connections` | gauge rises during each WS phase | never rises → handshake/fd limit; note the gauge is instantaneous, so 0 between iterations is normal |
| `ws.ok` in the summary | equals `SOAK_CONNS` per iteration | fewer → handshake failures (check `ws.error_kinds`) |
| `zim_queue_depth` | returns to ~0 | sustained growth → push worker falling behind |
| DB connections | pool size + small margin | `pg_stat_activity` near `max_connections` |
| WAL / disk | linear, retention catches up | checkpoint storms, archive failures |
| Logs | no `level=error` | `db_slow_query`, `push_failed`, panics |
| FDs | stable after warmup | linear growth from WS churn |

Useful commands while the run is active:

```bash
# RSS + FD trend
ps -o pid,rss,%cpu -p "$SOAK_PID"
lsof -p "$SOAK_PID" | wc -l

# DB sessions
psql -d zim -c "SELECT state, count(*) FROM pg_stat_activity
                WHERE datname='zim' GROUP BY state;"

# queue depth / connections
curl -s localhost:10000/metrics | grep -E 'zim_(queue_depth|ws_connections|messages)'

# errors in the JSON log
jq -c 'select(.level=="error" or .event=="db_slow_query")' /var/lib/zim/logs/zim.json | tail
```

## Failure triage

1. **RSS growth** — capture a heap profile. Zig exposes the GPA only in debug;
   for ReleaseFast, reproduce with a shorter Debug run under `heaptrack` /
   macOS `leaks`, or bisect by disabling features (WS push, event bus, zent).
   Check request-arena lifetime first: strings returned from services must be
   duplicated into `core.getAllocator()` when stored globally.
2. **Errors** — the CSV/JSON keeps only the first five error kinds per
   iteration; the raw `*.runs.jsonl` retains every iteration. Correlate the
   timestamp with the server log.
3. **p99 regression** — check `db_slow_query` entries and PostgreSQL
   `pg_stat_statements`; a growing `messages` table without vacuum shows up as
   seq scans on `(conversation_id, seq)`.
4. **WS handshake errors** — the server allows 30 handshakes/s per IP. Keep
   `--ws-rate` at or below 20, or raise `[gateway] ws_handshake_rate` behind a
   trusted proxy. A stale instance on the same port also manifests as resets.
5. **Queue depth** — verify the PGMQ extension exists and the push consumer is
   running; a missing `offline_url` is fine, but queued rows still accumulate.

## CI mode

`SOAK_SHORT=1` uses a 60-second window (two 30-second iterations by default).
`scripts/ci.sh` runs it when `RUN_SOAK=1`:

```bash
RUN_SOAK=1 scripts/ci.sh
```

A nightly pipeline should run the full 24h version against a dedicated
environment and upload `*.json` + `*.csv` as artifacts.

## Historical context

`docs/benchmark.md` records short performance baselines (ReleaseFast ~1.08k
msg/s, p99 ~39ms; WS 150/150). Those are capacity numbers, not a leak
qualification — only a full soak window can qualify 24h stability.

## Cleanup

```sql
DELETE FROM messages WHERE sender_id LIKE 'load_soak-%' OR receiver_id LIKE 'load_soak-%';
DELETE FROM conversations WHERE owner_user_id LIKE 'load_soak-%';
DELETE FROM users WHERE user_id LIKE 'load_soak-%';
```

Stop any leftover `load_test.py` first; foreign-key order matters (messages,
conversations, then users).
