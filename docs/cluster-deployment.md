# 3-Replica Cluster Deployment

Reference topology for running zim horizontally: one shared PostgreSQL, three
stateless API/WebSocket replicas, and nginx in front. This document records how
to run it and — more importantly — what was measured: **the replicas scale
request concurrency, but message throughput is bound by PostgreSQL**, so the
database must be sized before adding replicas.

Artifacts:

| File | Purpose |
|------|---------|
| `docker-compose.cluster.yaml` | 3 zim replicas + nginx + PG sizing, layered on `docker-compose.yaml` |
| `deploy/nginx/cluster.conf` | `least_conn` HTTP/WS upstreams, internal `/metrics`, retries |
| `deploy/config/cluster.yaml` | per-replica DB budget, LB-aware WS handshake limit, stdout logs |
| `migrations/022_messages_server_msg_id_index.sql` | index for the cross-replica fanout lookup (required) |
| `scripts/cluster_ws_fanout.py` | cross-replica push probe (receiver on C, send via LB) |
| `scripts/load_test.py` | HTTP + WS load; `--host` and `--hold` added for cluster work |

## Topology

```mermaid
flowchart TB
    client["Clients / load generator"]

    subgraph lb["nginx:1.27-alpine"]
        nginx["upstream zim_http (least_conn + keepalive)<br/>upstream zim_ws (least_conn)<br/>next_upstream error/timeout/502/503"]
    end

    client -->|":18000 HTTP"| nginx
    client -->|":18001 WebSocket"| nginx

    nginx -->|HTTP| a & b & c
    nginx -->|WS| a & b & c

    subgraph app["zim replicas (internal :10000/:10001)"]
        a["zim-a<br/>instance_id=zim-a"]
        b["zim-b<br/>instance_id=zim-b"]
        c["zim-c<br/>instance_id=zim-c"]
    end

    subgraph pg["postgres:16 (shared)"]
        db[("messages · conversations · auth_tokens<br/>zim_leases<br/>LISTEN/NOTIFY: zim_ws_push")]
    end

    a --> db
    b --> db
    c --> db
    a -. "pg_notify" .-> db
    db -. "NOTIFY" .-> b & c
```

Why no sticky sessions:

- Messages are committed before the push. A replica with no local socket for the
  receiver publishes a compact `NOTIFY` (`origin`, conversation,
  `server_msg_id`, receiver IDs). Every replica `LISTEN`s, re-reads the body by
  `server_msg_id`, and pushes only to IDs it actually holds
  (`src/modules/ws_fanout.zig`).
- Cron jobs are elected through `zim_leases`: one replica runs each job, and a
  crashed owner is replaced when its 10-minute lease expires.
- The only process-local state is the live WebSocket registry and the 10 s auth
  token cache; both are safe to lose.

## Run it

```bash
cp .env.example .env         # POSTGRES_PASSWORD / ZIM_JWT_SECRET
docker compose -f docker-compose.yaml -f docker-compose.cluster.yaml up -d --build

docker compose -f docker-compose.yaml -f docker-compose.cluster.yaml ps
curl -fsS http://localhost:18000/health
curl -fsS http://localhost:18000/ready
```

Optional CPU pinning (see [CPU limits](#1-cpu-limits-cause-a-thread-oversubscription-storm)):

```bash
ZIM_CPUSET_A=0-3 ZIM_CPUSET_B=4-7 ZIM_CPUSET_C=8-11 POSTGRES_CPUSET=12-15 \
  docker compose -f docker-compose.yaml -f docker-compose.cluster.yaml up -d
```

Only nginx publishes host ports (`18000` HTTP, `18001` WS). Replica ports and
the internal metrics listener (`:9090` on nginx) stay on the private network.
The base file's single `zim` service is moved to the `standalone` profile.

Tear down, including the database volume:

```bash
docker compose -f docker-compose.yaml -f docker-compose.cluster.yaml down -v
```

### Startup ordering

`zim-b`/`zim-c` wait for `zim-a` to be healthy. The first boot applies
migrations; concurrent first boots race on DDL (`CREATE TABLE IF NOT EXISTS` is
not atomic against a concurrent creator) and the loser aborts. In production run
migrations as a one-shot job, then start the replicas. Steady-state restarts of
individual replicas are independent.

## Sizing

Per replica:

| Component | Connections | Source |
|-----------|-------------|--------|
| legacy pool | `max_conns` = **24**, opened at boot | `src/modules/db_postgres/persistence.zig` |
| zent pool | `min(max(max_conns/2, 8), 16)` = **12** | `src/zent_db.zig` |
| ws_fanout `LISTEN` | **1** dedicated libpq connection | `src/modules/ws_fanout.zig` |
| **per replica** | **37** | |

```
replicas × (max_conns + min(max(max_conns/2, 8), 16) + 1) < 0.7 × max_connections
3 × 37 = 111  <  0.7 × 200 = 140        # overlay raises max_connections to 200
```

Measured peak during load: **108** sessions (`3 × 24 legacy + 3 × 12 zent`).
Container limits: zim `4 CPU / 1 GB / 512 pids`, PostgreSQL `4 CPU / 2 GB`,
nginx `128 MB / 1 CPU`; json-file logs rotate at 10 MB × 5 per container. All
overridable from `.env` (`ZIM_CPUS`, `ZIM_MEM_LIMIT`, `POSTGRES_CPUS`, ...).

The zent pool is the **write-transaction pool** (Phase 86 moved message sends
onto `TxClient`), not just the auth cache. Its cap of 16 per replica is a hard
ceiling on concurrent message transactions per replica — size `max_conns`
accordingly.

## Test results

Environment: OrbStack Docker 29.8.2, 16 vCPU / 8 GB VM, macOS arm64,
`ReleaseFast` image, PostgreSQL 16 in the same compose network (4 vCPU,
`max_connections=200`). Clients run on the host; the replicas were pinned
(`cpuset` 0-3 / 4-7 / 8-11) and PostgreSQL to 12-15.

### HTTP message throughput — exact requested command

`python3 scripts/load_test.py --users 30 --threads 30 --seconds 30`

| Target | Requests | Errors | ops/s | p50 | p95 | p99 |
|--------|----------|--------|-------|-----|-----|-----|
| **3 replicas + nginx** (`:18000`) | 10,433 | **0** | **347.0** | 79.7 ms | 154.8 ms | 224.1 ms |
| **1 replica direct** (`zim-a`, same config/PG) | 10,242 | 1,306 (11.3% of attempts) | 320.9 | 63.7 ms | 136.0 ms | 171.6 ms |
| Documented single-process host baseline (`docs/benchmark.md`) | 10,834 | 0 | 1,082 | 17.3 ms | 29.4 ms | 39.4 ms |

Interpretation: the cluster does **not** add message throughput here (+8%,
within noise) because the shared PostgreSQL saturates first. What it does add is
**concurrency headroom**: the single replica rejects 11.3% of sends
(`10016 PoolExhausted`, zent pool 12 vs 30 concurrent transactions) while the
cluster serves every request as `200`.

> These figures predate the Phase 95 futex pool fix; the single-replica 11.3%
> errors were the spin cliff. The post-fix host A/B (finding 3) is 1,077.7 ops/s
> with 0 errors at `max_conns: 10` / 30 threads. The cluster conclusion —
> PostgreSQL-bound, replicas add error-free concurrency rather than throughput —
> is unchanged.

Matched per-replica concurrency (10 threads total, 20 users / 10 pairs) makes the
same point cleanly:

| Target | ops/s | Errors | p50 | p99 |
|--------|-------|--------|-----|-----|
| 3 replicas + nginx | 341.6 | 0 | 26.4 ms | 70.7 ms |
| 1 replica direct | 346.2 | 0 | 25.8 ms | 72.1 ms |

Both are PostgreSQL-bound at ~350 msg/s (`zim_postgres` at 287% of 4 vCPU,
replicas at ~40% of one core each). Raising PostgreSQL from 2 to 4 vCPU did not
move the ceiling, and `pg_stat_activity` shows `Lock:transactionid` waits — the
remaining cost is lock/serialization work inside the database, not CPU or nginx.

### WebSocket

| Scenario | Result |
|----------|--------|
| 300 handshakes through the LB at 30/s (`--conns 300 --ws-rate 30`) | **300/300, 0 errors**, handshake+1001 p50 3.2 ms / p95 6.4 ms / p99 13.2 ms |
| Distribution (`zim_ws_connections` per replica) | **100 / 100 / 100** |
| 150 handshakes in the headline run | 150/150, p50 3.0 ms |
| Cross-replica push (B on zim-c, POST via LB) | **10/10 delivered**, 7 cross-replica receipts |

nginx upstream distribution over 18,442 sends: 6,177 / 6,068 / 6,197 — even
thirds. Read endpoints through the LB run at 929 req/s vs 1,148 req/s direct
(~20% proxy overhead), so the load balancer is not the bottleneck.

Cross-replica probe output (`scripts/cluster_ws_fanout.py`, receiver on
`zim-c` = `192.168.97.3`):

```
received=10 missing=[] cross_replica_receipts=7 ok=true
  via=lb upstream=192.168.97.4:10000 received=True cross_replica=True
  via=lb upstream=192.168.97.5:10000 received=True cross_replica=True
  via=direct upstream=192.168.97.5     received=True cross_replica=True
```

Note for client implementers: a non-GOB (legacy) client receives 2001 as a JSON
text frame `{"reqIdentifier":2001,"data":"<base64 protobuf>"}`, not a raw binary
frame. The probe decodes both.

### Cluster invariants

| Check | Result |
|-------|--------|
| All 3 replicas `/ready` healthy; nginx `/health` 200 | ✅ (health 0–5 ms) |
| Distinct identity in startup logs | ✅ `zim_region {region:"local", instance_id:"zim-a/b/c"}` |
| Migrations applied once | ✅ `zim-a: 21 applied`, `zim-b/c: 0 applied` |
| `zim_leases` owner per job | ✅ 2 rows, one live owner each |
| Only one replica logs the job lease | ✅ 2 × `"acquired":true` (one per job), 4 × `false` |
| `pg_stat_activity` peak | 108 / `max_connections` 200 (54%) |
| `/metrics` not exposed publicly | ✅ public `:18000/metrics` → **403**; internal `:9090` scrapes |
| Final runs error-free | ✅ 0 errors in the last 4 minutes of logs |

Lease evidence:

```
zim-b | {"event":"crontask_lease","task":"hourly-cleanup","owner":"3730ce...","acquired":true,"instance":"zim-b"}
zim-c | {"event":"crontask_lease","task":"daily-sync-prune","owner":"3fd20d...","acquired":true,"instance":"zim-c"}
zim-a | {"event":"crontask_lease","task":"hourly-cleanup","owner":"8ebe2c...","acquired":false,"instance":"zim-a"}
```

## Findings

### 1. CPU limits cause a thread-oversubscription storm

With only `cpus: 2.0` (no pinning), the Zig runtime sized its io/worker threads
from the CPU count it could see (16), spawning ~94–105 threads inside a
2-CPU quota. The container was throttled in **1,371 of 2,184 CFS periods**
(1,781 s of throttled time), and request latency jumped to 16–45 s. Pinning with
`cpuset` (or limiting the visible CPUs another way) dropped the process to 17
threads and eliminated throttling. The overlay therefore defaults to 4 CPUs and
supports `ZIM_CPUSET_*` / `POSTGRES_CPUSET`.

### 2. The cross-replica fanout lookup had no index (fixed)

`ws_fanout` re-reads every pushed message by `server_msg_id`. In a 3-replica
cluster that is two lookups per message, and there was no index on the column:

```
Limit  (actual time=45.423..45.424 rows=0)      -- 49,097 messages
  -> Seq Scan on messages  (Rows Removed by Filter: 49097)
```

~45 ms of PostgreSQL CPU per lookup; the database was pinned at 200% and the
cluster stalled at ~200–300 msg/s. `migrations/022_messages_server_msg_id_index.sql`
turns it into `Index Scan ... Execution Time: 0.118 ms` (~380×). This index is
**required** for cluster mode.

### 3. Per-replica pools were a hard concurrency cliff (fixed: futex wait)

`db_postgres` `acquire()` used to busy-wait (`tryLock` + `yield`) for a free
slot. With `max_conns: 10` the single-replica sweep showed a cliff:

| Threads (direct) | ops/s | Errors | p99 |
|---|---|---|---|
| 1 | 77 | 0 | 47 ms |
| 5 | 175 | 0 | 92 ms |
| 10 | 233 | 0 | 126 ms |
| 20 | 234 | 18 | 188 ms |
| 30 | **46** | 119 | **5,112 ms** |

**Phase 95 fix**: `acquire` now parks on a futex (`slot_waiters`) and `release`
wakes one waiter, so an over-subscribed pool queues instead of burning CPU. A/B
on one host, same client (30 users/30 threads, 10 s, ReleaseFast, `max_conns: 10`):

| Pool | ops/s | p50 | p99 |
|---|---|---|---|
| old spin | 14.6 | 2,108 ms | 5,970 ms |
| new futex | **1,077.7** | 26 ms | 63 ms |

`max_conns: 20` gives 1,089 ops/s / p99 70 ms. Sizing `max_conns` (and therefore
zent) above peak concurrent sends is no longer required for *stability*, only for
headroom; the zent write pool still caps at `min(max_conns/2, 16)`.

**Phase 97**: the zent pool now sets `max_wait_ms = 2000`. Previously its
non-blocking default returned `PoolExhausted` (`10016`) for ~11% of requests when
30 senders competed for 12 slots; those requests now queue (bounded by 2 s)
instead of failing fast. The cap still bounds write concurrency; requests that
cannot get a slot within 2 s still get a 503.

### 4. Throughput is PostgreSQL-bound, not replica-bound

Evidence gathered at ~375 msg/s across three replicas:

- PostgreSQL 287% of 4 vCPU; every zim replica ~40% of one core.
- `pg_stat_activity` non-idle waits: `Lock:transactionid`, `Lock:object`,
  `LWLock:WALWrite`, `IO:WALSync`.
- Raising PostgreSQL from 2 to 4 vCPU moved nothing (401 → 375 msg/s, noise).
- Single replica and 3-replica cluster both land at ~320–350 msg/s for the same
  client load; matched 10-thread runs are identical (342 vs 346 msg/s).

Each message costs roughly **7 ms of PostgreSQL CPU** (transaction + conversation
upserts + seq + fanout lookups), so a single PostgreSQL needs serious per-core
headroom before replicas pay off.

### 5. Fanout publishes even when nobody is online (body read now gated)

For a single chat the send path publishes a NOTIFY whenever the receiver has no
local socket — including when the receiver has no socket **anywhere** (true for
the whole HTTP load test). In a 3-replica cluster that used to be two extra
message lookups per send: the NOTIFY itself plus a `messages` body read on every
receiving replica.

**Phase 95** gates the body read in `handleNotification`: a replica checks
`hasLocalClient` for the notification's user IDs first and returns if it holds
none. Offline receivers now cost only the sender's NOTIFY; the body lookup runs
only on replicas that actually hold a recipient. The sender-side NOTIFY remains;
removing it needs a `user_online_status` query per message, which is not clearly
a win for 1:1 chats (and presence is per-user, not per-connection).

### 6. PostgreSQL restart: readiness gap and zent recovery (fixed)

Restarting the PostgreSQL container (new IP) initially left all three replicas
answering `/ready` 200 while `/account/login` failed with `10004` — `/ready` only
probed the legacy pool at the time. Retrying recovered. We re-ran the sequence
locally (`pg_terminate_backend` on every `zim` backend): **one failed login,
then success**, so the "never recovered" first reading was not reproducible.

The residual failure was fixed upstream in
[zent#3](https://github.com/chy3xyz/zent/issues/3) (commit `8511655`,
`snap-2026-12-09`): the four `PQexec*` `NULL` branches and `ping()` now mark the
connection `dead`, so the failing call no longer recycles the corpse. zim is on
that snapshot; a client retry is still good practice one request after a
failover.

Two zim-side gaps surfaced here: `/ready` now also probes the zent pool with
`exec` (which runs `ensureAlive`, so a stale connection is evicted by the probe),
and the auth service no longer turns a storage error into `UserNotFound`.

### 7. nginx behavior is good

`least_conn` split 300 WebSocket connections exactly 100/100/100 and HTTP evenly;
`proxy_next_upstream` covered recreated upstreams; `resolve` + Docker DNS picked
up new container IPs without a reload; `/ws` and bare-path handshakes both work;
the 3600 s WS read timeout and upgrade headers are correct. `/metrics` is 403 on
the public listener and served only on the internal `:9090` listener.

### 8. Lease expiry pauses cron after a full restart

The 10-minute lease survives restarts by design, so after a full cluster restart
the new processes are denied until the old lease expires (`acquired:false` until
then). A full-stack restart therefore delays the hourly cleanup by up to 10
minutes. Acceptable, but worth knowing during incident response.

## Recommendations

1. **Fix the database first.** Run 022 (index) and size PostgreSQL for ~7 ms CPU
   per message; add replicas only after the database has headroom. For ≥1k msg/s
   plan vertical PG scaling plus connection pooling, or shard conversations.
2. **Size pools to concurrency, not to replicas.** `max_conns` should exceed the
   peak concurrent sends a replica will see for headroom; the futex wait now
   queues overload instead of collapsing it. zim caps the zent pool at
   `min(max_conns / 2, 16)` and waits up to 2 s for a write slot, so write
   transactions saturate there first; size `max_conns` for the target p99.
3. **Pin CPUs or match the limit to the visible CPU count.** Otherwise the
   runtime spawns one io worker per visible CPU and CFS throttling collapses
   latency. `cpuset` also isolates replicas from PostgreSQL.
4. **Fanout body reads are gated by local recipients** (Phase 95), so an offline
   receiver no longer costs a `messages` lookup on every replica. If you also
   want to skip the sender's NOTIFY, add a `user_online_status` check and measure
   it first (it adds a query per message). Consider batching conversation/seq
   updates.
5. **Run migrations as a one-shot job** before scaling replicas; keep the
   ordered first boot in compose for small deployments.
6. **Run one replica per host/zone**, point `/metrics` scrapes at each replica
   (`zim_ws_connections`, `zim_http_request_duration_seconds`,
   `zim_db_query_duration_seconds`), and alert on `PoolExhausted`,
   `zim_ws_connections` drops and PostgreSQL lock waits.
7. **Keep client retries across a database restart/failover.** `/ready` now
   covers both pools, and zent#3 is fixed in `snap-2026-12-09` (dead connections
   are evicted on the failing call). See finding 6.
8. **Raise `ws_handshake_rate` behind an L7 proxy** — every client shares the
   proxy IP unless X-Real-IP is forwarded (nginx does; the cluster config uses
   100/s per IP).

## Reproduction notes

```bash
# 1) Start (fresh volumes)
docker compose -f docker-compose.yaml -f docker-compose.cluster.yaml down -v
ZIM_CPUSET_A=0-3 ZIM_CPUSET_B=4-7 ZIM_CPUSET_C=8-11 POSTGRES_CPUSET=12-15 \
  docker compose -f docker-compose.yaml -f docker-compose.cluster.yaml up -d --build

# 2) Headline HTTP/WS load through the LB
python3 scripts/load_test.py --api 18000 --ws 18001 --users 30 --threads 30 --seconds 30

# 3) 300 WS connections + distribution (hold the sockets while scraping)
python3 scripts/load_test.py --api 18000 --ws 18001 --users 30 --threads 30 \
  --seconds 3 --conns 300 --ws-rate 30 --hold 30 &
docker compose -f docker-compose.yaml -f docker-compose.cluster.yaml exec -T nginx \
  sh -c 'for i in a b c; do printf "%s=" $i; wget -qO- http://zim-$i:10000/metrics | awk "/^zim_ws_connections /{print \$2}"; done'

# 4) Cross-replica push (OrbStack routes container IPs from the host; otherwise
#    run this in a container attached to the compose network and use zim-a/c)
A=$(docker inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' zim-zim-a-1)
C=$(docker inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' zim-zim-c-1)
python3 scripts/cluster_ws_fanout.py --api http://localhost:18000 \
  --recv "ws://$C:10001" --sender "ws://$A:10001" --direct-api "http://$A:10000"

# 5) Leases and connections
docker compose -f docker-compose.yaml -f docker-compose.cluster.yaml exec -T postgres \
  psql -U zim -d zim -c "select name, owner, expires_at > now() as live from zim_leases;"
docker compose -f docker-compose.yaml -f docker-compose.cluster.yaml exec -T postgres \
  psql -U zim -d zim -tAc "select count(*) from pg_stat_activity where datname='zim';"
```

Single-replica baseline: publish one replica's ports with a temporary override
(`zim-a` -> host `18010`/`18011`), run the same command with
`--host 127.0.0.1 --api 18010 --ws 18011`, then remove the override.
