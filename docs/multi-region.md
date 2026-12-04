# Multi-region design

Status: **design + incremental hooks**. zim currently runs as a single-region
modulith against one PostgreSQL primary. This document describes how to take it
multi-region without pretending the code is already there, and gives a phased
plan with cost ranges.

The one rule that keeps this tractable: **one writer**. Every write goes to a
single PostgreSQL primary; regions add read replicas, regional WebSocket
frontends, and failover. Active-active writes are explicitly out of scope.

## 1. Topology options

| Option | Writes | Reads | WS | RPO / RTO | Complexity | When |
|--------|--------|-------|----|-----------|------------|------|
| A. Single region + global edge | primary | primary | primary region | 0 / regional outage = downtime | low | first 100k users, one continent |
| B. Active-passive | primary | primary (+ optional replica) | primary, warm standby idle | ≤ seconds / 5–30 min | medium | compliance / disaster recovery |
| C. Regional reads | primary | regional replicas | regional nodes → primary for writes | replica lag / same as B | high | read-heavy, global audience |
| D. Regional WS + read replicas | primary | regional replicas | regional, bridged fanout | replica lag / same as B | high | low-latency chat on 3+ continents |
| E. Active-active | multi-master | local | local | conflicts | very high | not recommended |

Recommended path: **A → B → C/D**. Most products never need E; single-writer
ownership (sharding by user/group home region) is a better scaling story than
multi-master if writes ever exceed one primary.

## 2. Reference topology (phase D)

```text
                    GeoDNS / anycast (api.example.com, ws.example.com)
                       │                 │                  │
             ┌─────────┴──────┐  ┌───────┴────────┐  ┌──────┴─────────┐
             │  eu-central-1  │  │   us-east-1    │  │  ap-southeast-1│
             │  zim × N       │  │  zim × N       │  │  zim × N       │
             │  PG replica    │  │  PG replica    │  │  PG replica    │
             │  edge cache    │  │  edge cache    │  │  edge cache    │
             └────────┬───────┘  └───────┬────────┘  └──────┬─────────┘
                      │  writes + auth   │                  │
                      └──────────────┬───┴──────────────────┘
                                     ▼
                         primary PostgreSQL (single writer)
                         PGMQ, leases, LISTEN/NOTIFY, object bucket
                                     │
                         streaming replication (async or sync quorum)
                                     ▼
                              regional replicas
```

- **Primary region** owns PostgreSQL, PGMQ, `zim_leases`, the object bucket
  (or bucket with cross-region replication), and the authoritative
  `LISTEN/NOTIFY` channel.
- **Regional zim** serves HTTP and WebSocket locally. Writes and token checks
  go to the primary; read-only endpoints may use the local replica.
- **RTC/SFU** stays region-local; cross-region calls need a media relay and are
  out of scope for this document.

## 3. Routing

### DNS / anycast

- `api.example.com` / `ws.example.com` resolve via GeoDNS latency or geolocation
  records to the nearest healthy region. Route 53 latency records, Cloudflare
  Load Balancer, NS1, or an anycast L4/L7 service all work.
- Health checks must target `/ready` (it executes `SELECT 1`), not `/live`.
  Use a **write-path** check as well: a regional node that cannot reach the
  primary must be removed from the write pool even if its local replica is up.
- Keep TTL short (30–60s) for failover, or use anycast/anycast-like routing
  where the data plane withdraws a failed region automatically.
- TLS terminates at the edge per region. A wildcard certificate for
  `*.example.com` or per-region certificates both work; clients must validate
  the public name, not the region name.
- Do **not** require sticky sessions: HTTP is stateless, and a WebSocket client
  reconnects to whatever region DNS returns.

### Region-aware API base

Clients need to know which region they are talking to, and be able to move:

1. **Static bootstrap** (today): the app's server config points at
   `https://api.example.com`. GeoDNS does the rest.
2. **Discovery** (recommended): `GET /health` now includes the configured
   region, and a discovery endpoint can return:
   ```json
   {
     "region": "eu-central-1",
     "api": "https://eu-central-1.api.example.com",
     "ws": "wss://eu-central-1.ws.example.com",
     "primary": "eu-central-1",
     "regions": ["eu-central-1", "us-east-1", "ap-southeast-1"]
   }
   ```
   The client caches endpoints, prefers the lowest RTT, and falls back on
   connect/handshake failure.
3. **Config label**: set `[gateway] region` on every instance:
   ```ini
   [gateway]
   region: "eu-central-1"
   ```
   It is emitted in the `zim_region` startup log and in `/health`:
   ```json
   {"status":"UP","timestamp":...,"components":{...},"region":"eu-central-1"}
   ```
   This makes "which region answered?" observable without a new service.

### Client failover

- On HTTP 5xx/timeout, retry idempotent requests against the next region; never
  retry `send_msg` blindly (a retry needs the same `clientMsgID`, which zim
  deduplicates).
- On WS close/timeout, reconnect with jitter to the next region; pull by seq
  (`1002`/`1005`) after reconnect to fill the gap.
- Re-login is only required when tokens are invalid (e.g. the failover DB was
  restored to a point before the token was issued, or the JWT secret rotated).

## 4. Data consistency

### Single writer

All mutations—messages, conversation seq, group membership, friend state,
auth tokens, leases—execute on the primary. Conversation `max_seq` allocation
is a primary-side `UPDATE ... RETURNING`; replicas never allocate seq. This is
the conflict-avoidance mechanism: there is no merge path because there is no
second writer.

### Read-your-writes

Asynchronous replicas can lag. A user who sends a message and immediately opens
the conversation must not see an older `max_seq`.

Options, in order of effort:

1. **Route post-write reads to the primary** for a short window. The gateway
   can tag a session with `last_write_lsn` (returned from the write transaction)
   and send reads with a consistency requirement until the replica confirms
   `pg_last_wal_replay_lsn() >= last_write_lsn`. A simple version: always use
   the primary for the conversation/message read endpoints, replicas only for
   profiles, search, statistics, and media metadata.
2. **Replica lag gate**: before using a replica, compare
   `pg_last_wal_replay_lsn()` on the replica with the primary LSN captured at
   login. If lag > threshold (e.g. 5s or 50 MB), route to the primary. On a
   healthy network this is a single cheap query.
3. **Sticky consistency token**: return `X-Zim-LSN` on writes; require the
   client to send it on the next read. More work for every SDK.

Auth and token validation **must** use the primary: a token written by login
may not exist on a lagging replica, which would look like a random 401 storm.

### Replica lag handling

- Monitor `pg_last_wal_replay_lsn()` and
  `pg_last_xact_replay_timestamp()` per replica.
- If replay lag exceeds the SLO (say 10s), remove the replica from the read
  pool; serve reads from the primary or return a retryable 503.
- Cap replica read concurrency separately from the primary pool. Current zim
  has one `[database]` pool; multi-region needs a read-pool config and a
  read/write router before phase C.
- Presence (`user_online_status`) and statistics are eventually consistent;
  document that in client UX (e.g. "last seen" may be a few seconds stale).
- Object storage presigned URLs are region-specific: set `public_endpoint` to a
  CDN/regional endpoint clients can reach, or replicate the bucket and sign
  against the nearest endpoint.

### Schema migrations

Run migrations once, on the primary, during a maintenance window. Regional
instances must not race the migration runner. Today every zim instance applies
migrations at startup; in multi-region, gate the runner behind the lease or a
dedicated migration job and start regional instances only after the primary
schema is ready. Rolling upgrades must be backward compatible for one version.

## 5. Cross-region WebSocket fanout

### Why the current mechanism stops at the primary

`src/modules/ws_fanout.zig` publishes a compact `NOTIFY zim_ws_push` on the
primary database and every instance listening on that database pushes to its
local connections. PostgreSQL **does not replicate NOTIFY messages to
standbys**. A regional WS node connected only to a local replica would never
receive the notification.

### Options

| Option | How | Pros | Cons |
|--------|-----|------|------|
| A. LISTEN on primary | every regional WS node keeps one LISTEN connection to the primary | no new infra; works with current code (point fanout at primary) | cross-region connection; receiver re-reads message from primary (extra RTT) |
| B. NATS bridge | primary side publishes `zim.push.<region>.<user>`; regional subscribers push locally | low latency, durable JetStream option, decoupled | new cluster + deploy + monitoring |
| C. Redis Streams/pub-sub | primary publishes to a stream; regional consumers | familiar, simple | lossy pub/sub unless Streams + consumer groups; persistence tuning |
| D. Region affinity | user's WS pins to a home region; all pushes route there via bridge | predictable, good for RTC/presence | needs user→region map and re-homing on failover |

Recommended: **A for phase B**, **B for phase D**. NATS subjects scale better
than a single `LISTEN` connection and support queue groups per region.

The notification should stay small: `origin`, conversation ID, server message
ID, notification flag, and the target user IDs (chunked under 8 KB). Receiving
nodes fetch the message by `server_msg_id` from their read source, or the
bridge can carry the encoded payload when it fits.

Delivery semantics:

- At-least-once push; clients dedupe by `serverMsgID` and fill gaps with
  `1002`/`1005` by seq.
- Never rely on push ordering; seq is the ordering authority.
- A push to a user with no connection in any region is dropped (offline push
  via PGMQ/FCM handles that path).

### Presence and kicks

- The local WS registry is authoritative only for local sockets. Cross-region
  presence should come from `user_online_status` (eventually consistent) or a
  presence service; do not fan out every heartbeat.
- Admin block/force-logout must broadcast a kick to every region (current
  `publishKick` pattern, extended through the bridge). Until then, a kicked
  user can stay connected in another region.

## 6. Conflict policy

- **Messages**: no conflicts by construction; `serverMsgID` is globally unique
  (UUID), `seq` is per-conversation and primary-allocated. A retried send with
  the same `clientMsgID` is idempotent.
- **Conversation state**: `max_seq`/`has_read_seq` use monotonic `GREATEST`
  updates on the primary. Read receipts can arrive out of order; monotonicity
  makes them safe.
- **Profile/group metadata**: last-write-wins on the primary is acceptable, but
  it is **not** a multi-master CRDT. If active-active is ever required, shard
  ownership by user/group and route all writes for an entity to its home
  region; do not add LWW merge at the database layer.
- **Deletes**: tombstones already exist for messages (`is_deleted`/recall) and
  incremental sync; keep them long enough for the slowest region/client.
- **Sequence IDs**: never generate per-region seqs. If write throughput ever
  exceeds a single primary, use a global allocator service or range leases,
  not local counters.

## 7. Failover

### Active-passive (phase B)

1. **Fence the old primary** (`STONITH`, cloud instance stop, or revoke its
   network) before promotion. Two writable primaries corrupt data.
2. Confirm the standby has replayed all available WAL:
   ```sql
   SELECT pg_last_wal_receive_lsn(), pg_last_wal_replay_lsn();
   ```
3. Promote (`pg_ctl promote` / managed failover). Update the DB endpoint or
   DNS record used by `[database] host`.
4. Start/restart zim in the new primary region (or reload config if the
   endpoint changed). Run migrations check; verify `/ready`.
5. Point GeoDNS at the surviving region; keep the old region out of rotation.
6. Clients reconnect; they re-login only if the JWT secret or token table was
   rolled back.

RPO is the replica lag at failure (async) or 0 (sync quorum, at the cost of
cross-region write latency). RTO = detection + fencing + promotion + app start
+ DNS TTL. Measure it; typical managed-PG failover is 1–5 minutes, DNS adds up
to the TTL.

### Active-passive with regional WS (phase C/D)

- Regional WS nodes can stay up while the primary fails over, but they cannot
  accept writes or validate new tokens until the new primary is reachable.
- Drain them (`/ready` fails), let clients reconnect to the promoted region,
  then bring read paths back gradually.
- Region-affine users may need re-homing; use the discovery endpoint to tell
  clients the new primary region.

### Split-brain checklist

- One writer enforced at the network/DB layer, not just app config.
- Fencing before promotion; never "promote and hope".
- `zim_leases` are only meaningful on the primary. If regional instances share
  one primary they cooperate; separate primaries would run duplicate cron jobs.
- Monitor for two primaries (`pg_is_in_recovery()` on every node).

## 8. Phased plan and indicative costs

Prices are order-of-magnitude USD/month for a small/medium SaaS; cloud region,
instance family, storage, and egress change them by 2–5x. Use them for
prioritization, then price the actual bill.

### Phase 0 — single region, production-grade (today)

- 1 primary PostgreSQL (HA optional), 2+ zim replicas, PITR bucket, CDN for
  media.
- **Cost**: ~$200–600/mo small (4 vCPU/16 GB DB + 2×2 vCPU app + storage),
  ~$1–3k/mo medium.
- **Gain**: solid RPO/RTO inside one region; no code changes.

### Phase 1 — global edge (weeks)

- GeoDNS/anycast + regional TLS termination, proxying to the single origin;
  static assets and object downloads via CDN.
- **Cost**: +$20–200/mo edge/LB + egress; no DB cost.
- **Gain**: faster TLS/connection setup, DDoS absorption. Write RTT still
  crosses to the origin. This is the cheapest "multi-region" improvement.

### Phase 2 — warm standby region (1–2 months)

- Streaming replica in region B, idle zim deployment, cross-region bucket
  replication, failover runbook + quarterly drill.
- **Cost**: +1× primary DB (~$120–800/mo), +standby app (can be scaled to zero
  or 1 small replica), +cross-region WAL/storage transfer. Small: ~$300–700/mo
  total; medium: ~$2–4k/mo.
- **Gain**: regional disaster recovery, RPO seconds, RTO 5–30 min.

### Phase 3 — regional read replicas + read/write split (2–4 months)

- Read replicas per region; DB router in zim (read pool vs write pool);
  consistency token / lag gate; move profiles/search/statistics to replicas.
- **Cost**: +1 replica per region (~$150–800/mo each) + engineering.
- **Gain**: local read latency; primary offload. Writes still cross-region.

### Phase 4 — regional WS + bridged fanout (2–4 months)

- Regional WS nodes, NATS JetStream or Redis Streams bridge, region-aware
  discovery, client failover, presence strategy, kick broadcast.
- **Cost**: NATS cluster (~$100–500/mo managed or 3 small nodes), egress for
  pushes (~$50–500/mo), replicas from phase 3. Medium total: ~$2–5k/mo.
- **Gain**: local push latency, regional WS capacity, better mobile behavior.

### Phase 5 — active-active / sharded writers (only if needed)

- Home-region ownership per user/group, global ID/seq service, cross-region
  transactions or sagas, conflict-free presence, multi-primary failover.
- **Cost**: 3+ regions × (DB + app + bridge) + significant engineering; often
  $10k+/mo and a dedicated team.
- **Gain**: write locality and regional survival. Most IM products do not need
  this; single-writer + read replicas scales to very large read volumes.

### Decision guide

| Requirement | Recommended |
|-------------|-------------|
| "Users in 3 continents, chat must feel local" | C/D |
| "Survive a region outage, RPO < 1 min" | B (then C/D) |
| "Read-heavy global feed/search" | C |
| "Zero downtime during regional failure, writes local" | E or sharded single-writer (phase 5) |
| "Cheapest improvement now" | A + PITR (phase 0/1) |

## 9. What is already in the code

- `[gateway] region` config label (default empty), emitted in the
  `zim_region` startup log and `/health`; useful for GeoDNS verification.
- `ws_fanout`: compact `LISTEN/NOTIFY` fanout, origin dedupe, chunked user IDs,
  cross-replica kick. Works across instances **attached to the same primary**.
- `zim_leases`: single-instance cron election on the primary. Keep crontask
  enabled only where it can reach the primary.
- `scripts/cluster_smoke.sh` + `sdk_cluster_smoke`: two instances, one primary,
  push from A to B. This is the phase-0/2 building block.
- Auth tokens live in PostgreSQL and are validated against the DB; keep the
  same `[jwt] secret` in every region or tokens stop working on failover.
- Object storage presigning uses `[object_storage] public_endpoint`; set it to
  a client-reachable regional/CDN name, not an internal Docker DNS name.

## 10. Gaps / required work before production multi-region

1. **Read/write DB router** — zim has one pool; phase C needs separate read
   and write endpoints and a consistency policy.
2. **WS bridge** — LISTEN/NOTIFY does not cross replicas; phase D needs NATS or
   an equivalent. Until then, keep WS nodes on the primary region.
3. **Client discovery/failover** — current apps use a static server address;
   GeoDNS failover works only after reconnect, and there is no endpoint list.
4. **Presence** — `user_online_status` is eventually consistent; subscriptions
   (`2005`) are process-local.
5. **Push queue** — PGMQ lives on the primary; regional consumers need primary
   access or a bridge.
6. **Migrations** — gate the startup migration runner to one instance/region.
7. **Observability** — add region labels to every metric/log and a
   cross-region lag dashboard before phase C.
8. **Cost/security** — cross-region replication and bucket replication must be
   encrypted in transit; egress is usually the largest hidden cost.
