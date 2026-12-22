# zent Sharding + Read-Replica Plan (zim)

> Status: design (not implemented). Verified against zent **v0.99.5** (`~/zig_ws/zent`)
> and zim at Phase 123 (single PostgreSQL primary, ~1.1–1.5k msg/s ReleaseFast; `docs/benchmark.md:58,107,116`).
> Default deployment stays single-primary: **all new config keys absent = today's behaviour unchanged**.

## 1. Goal and non-goals
Raise the single-PG write ceiling by wiring zent's shipped `StringShardRouter` / `PoolSet(PostgresDriver)`
(sharding) and `ReadWritePool` (read replicas) into `src/zent_db.zig`, keeping the legacy single-pool path
as fallback. Non-goals: cross-shard transactions (zent has none), OpenIM HTTP/WS contract changes,
replacing `migrations/*.sql` as DDL source of truth.

## 2. What zent v0.99.5 provides (verified in source)
### 2.1 Driver/client binding — one shard per client and per transaction
- `EntityClient` stores `driver: sql_driver.Driver` (`src/codegen/client.zig:146-147`); `Query`/`Create`/`Update`/`Delete` builders copy it (`:190-255`). `makeClient(infos, allocator, driver)` (`:568-581`) binds one driver and allocates nothing without interceptors. `TxClient` holds one `tx: sql_driver.Tx` (`:436-445`); `beginTxFromDriver(infos, driver, allocator)` (`:719-740`) starts a tx on that driver's single connection. **A transaction cannot span shards.**
- `Driver` is `ptr + vtable` (`src/sql/driver.zig:613-650`) whose vtable sees only `(sql, args)` — a routing driver would have to infer the key from SQL text, **rejected**. Routing happens at the driver/client boundary: cached per-shard clients, or zero-alloc per-request `makeClient(schema_infos, alloc, drv)`.
- `zent.sql_scan.queryAll/queryOne` take the `Driver` as a parameter (`src/sql/scan.zig:811-814,871-874`): raw read DTOs can use a replica driver, typed writes the primary.

### 2.2 `StringShardRouter` + `PoolSet` (`src/services/shard.zig`, `zent.shard`, `src/root.zig:128`)
- `StringShardRouter.init(alloc, shard_count)` (`:107-127`); `assign(key, idx)` dupes keys into an in-memory map (`:130-141`); `route(key)` = explicit map else FNV-1a 64 `% shard_count` (`:93-100,144-149`); empty key → `error.EmptyShardKey`. `move` (`:152-163`) changes mapping only — **zent does not move rows** (`BEST_PRACTICES.md:1395-1396`). Map is not persisted (reload pins at boot); hash fallback needs no state.
- `PoolSet(D).init(alloc, n, &pools, .{ .circuit_failures = 3, .circuit_cooldown_ms = 5000 })` (`:176-216`) borrows N heap-stable `*ConnPool(D)`. `driverForKey(&router, key)` / `poolForKey` (`:276-284`) route and check the per-shard circuit (`noteShardFailure`/`noteShardSuccess`, `:236-250`); a tripped shard returns `error.ShardUnavailable` (`:270-274`) — **no cross-shard fallback**. `probeShards()` (`:260-268`); `driverForTenant(router, i64)` (`:298-300`). `ShardedEnv`/`PooledEnv` (`src/services/helpers.zig:134,214`) are SQLite test assemblers (i64 router, no `PoolSet`/circuit) — not used by zim.

### 2.3 `ReadWritePool` (`src/sql/read_write_pool.zig`, `zent.sql_read_write_pool`, `src/root.zig:43`)
- `init(alloc, &primary_pool, &.{&replica_pool}, .{ .sticky_ms = 1000, .lsn_wait_ms = 0, .on_replica_error = .fallback_primary, .circuit_failures = 3, .circuit_cooldown_ms = 5000 })` (`:50-64,87-104`).
- `write()` / `readYourWrites()` always primary (`:115-124`); `read()`/`readIndex()` pick a healthy replica round-robin, or primary while sticky (`:274-311`). `noteWrite()` arms the sticky window and, when `lsn_wait_ms > 0`, captures `pg_current_wal_lsn()` (`:130-163`) and waits for `pg_last_wal_replay_lsn() >= lsn` (`:195-230`).
- `OnReplicaError = .fallback_primary | .fail | .retry_other_replica` (`:30-43`); `noteReplicaFailure(i)` / `noteReplicaSuccess(i)` / `probeReplicas()` (`:234-269`).

### 2.4 Metrics, env contract, limits
- `zent.sql_pool_metrics.Bridge` is per-pool (callback context pointer, `src/sql/pool_metrics.zig:64-107`); `writePrometheusLabeled(w, Labels{ .pool, .role, .replica, .shard }, stats)` (`:32-50,150-166`) emits `zent_pool_*` labeled `role="primary"|"replica",replica=i,shard=k`. zim has one unlabeled bridge today (`src/zent_db.zig:48,224-230`).
- Env keys are a cross-repo contract: `ZENT_POOL_*`, `PG_REPLICA_DSN` / `DB_REPLICA_URL` (`BEST_PRACTICES.md:1214-1226`). Pool size and connect factory are **restart-only** (`:1228-1234`). Call-site notes: `UPGRADING.md:617-631,672-691`.

## 3. zim integration surface (verified)
- `src/zent_db.zig`: one `ConnPool(PostgresDriver)` (`:30,85-108`; `min=1`, `max=min(max_conns/2,16)`, `max_wait_ms=2000`, `health_check_on_borrow=false`), one global `ClientType` on `pool.asDriver()` (`:113`), keyless `getClient()`/`getDriver()` (`:232-241`), `TxClientType` (`:204`), `LegacyExecAdapter` (`:127-201`), `deinit` (`:206-220`).
- zent schemas cover only 4 tables (`src/zent_schemas.zig:10,32,48,78`); most access is raw SQL via `zent_db.getDriver()` (≈161 sites in admin/office/third/bot/auth/conversation/rtc/message persistence) or legacy `db_postgres` (`src/modules/db_postgres/root.zig:25-35`; ≈179 legacy query/exec sites).
- **Legacy client stays single-DB** and owns: `ensureMigrations` (`db_postgres/root.zig:57-135`), `ws_fanout` `pg_notify` + `LISTEN` on `zim_ws_push` (`src/modules/ws_fanout.zig:38,199,213,225`), PGMQ queues (`src/modules/queue/persistence.zig:35-107`), `zim_leases` (`crontask/persistence.zig:53`), `sync_delta` (`src/modules/gateway/sync_delta.zig:34-63`).
- Config: `DatabaseConfig` (`src/modules/config/model.zig:1-10`), parsed at `config/service.zig:264-270`; `${ENV}` expansion at `:23`.
- Single-`TxClient` transactions: `sendInTx` (`message/service.zig:181-240`; message INSERT + `seq_conversations` upsert folded into one statement, `message/persistence.zig:247-255`; conversation upserts in `syncConversationZent` `:705-820`, whose group branch reads `group_mod.getGroupMembers` on a *separate* connection `:756-760`); friend accept/delete (`friend/persistence.zig:94-109,233-245`); group addMembers/transfer/dismiss (`group/persistence.zig:325,369,387-410`); user delete cascade (`user/persistence.zig:181-205`); RTC create/close (`gateway/rtc_persistence.zig:67-98,100-120`).
- FKs (migrations 001/002/011): `auth_tokens.user_id → users`, `group_members.group_id → groups`, `group_requests.group_id → groups`, `workmoment_reads.work_moment_id → work_moments`, `tag_members.tag_id → tags`, `department_members.department_id → departments`. `messages`, `seq_conversations`, `conversations`, `friends`, `blacks`, `friend_requests` have **no FK**.
- Sync triggers (migrations `016:75,95,119,144,166`, `017:32`) write `sync_heads`/`sync_changes` in the **same DB/transaction** as the source row.

## 4. Routing key analysis
### 4.1 messages + seq_conversations + conversations
| Option | Shard key | Send tx | Owner reads | Sync (`conversation`) |
|---|---|---|---|---|
| **A (recommended)** | `conversation_id` | single shard, atomic (all owners' rows co-locate) | `getByOwner`/`getByOwnerSince` fan-out all S shards + merge by `update_time` | trigger on conv shard; owner-keyed version scatters (§7) |
| B | `owner_user_id` | spans message shard + every participant's owner shard → **not atomic** | single shard | single shard |

Option B breaks `sendInTx` for every message and zent has no 2PC. **Recommend A**: hash the full `conversation_id` (`si_<a>_<b>`, `sg_<gid>`, `n_...`; `message/model.zig:180-200`). Writes (`sendInTx`, `markRead` `message/persistence.zig:503-512`, recall/edit/delete by `conversation_id`) stay single-shard; `getByConversation`/`getBySeqRange`/`getBySeqList`/`getMaxSeq` stay single-shard. `getByOwner` (`conversation/persistence.zig:403`), `getByOwnerSince` (`:432`) and `getSortedConversationList` become a bounded fan-out (S ≤ 8 indexed queries, merge/sort in app) — the main read cost of option A.

### 4.2 Table → key map
| Domain / tables | Key | Non-local operations |
|---|---|---|
| messages, seq_conversations, conversations, msg_group_read, group_message_read, msg_pinned, encryption_keys | `conversation_id` | co-located; owner list = fan-out; `deleteUser` message delete (`message/persistence.zig:564`), `count()` (`:542`), `client_msg_id` probe (`:623`) = fan-out |
| friends, blacks, friend_requests | **sorted-pair** (`min:max`) | two directional rows + request on one shard → accept/delete stay atomic (`friend/persistence.zig:94,233`), `isFriend`/`isBlack` (`:392,406`) single-shard; `getFriends`/`getBlacks`/apply lists = fan-out. Alt `owner_user_id`: owner reads single-shard but accept/delete tx spans 2 shards; sync scopes `friend`/`black` are owner-keyed |
| users, auth_tokens, user_commands | `user_id` | FK + delete cascade co-locate; token embeds user id (`zim_{user_id}_{hex}`, `auth/service.zig:475-490`) → `parseToken` routes by prefix (fan-out fallback if malformed); or keep auth_tokens on control (§7) |
| auth_verification_codes, client_configs, notification_accounts, user_online_status, subscribe_users | control (global) | tiny, hot cross-user lookups (online status, code verify) — avoid fan-out |
| groups, group_members, group_requests | `group_id` | dismiss/add/transfer single-shard; `getJoinedGroups` (`group/persistence.zig:411,433`) = fan-out by `user_id` |
| collects, tags, tag_members, work_moments, workmoment_reads | author `user_id` | FK pairs co-locate; friend feed (`office/persistence.zig:147-163`) → app-side fan-out (subquery on `friends` breaks) |
| fcm_tokens, app_logs, bot_agents | `user_id` | bot create also touches control `notification_accounts` → non-atomic cross-DB (accept) |
| rtc_meetings, rtc_participants, rtc_invites | `room_id` | create/close single-shard; `archiveStaleMeetings` (`rtc_persistence.zig:50`) + list = fan-out |
| admin tables (`admin_blocks`, `admin_accounts`, `app_versions`, `default_users`, `default_groups`, `applets`, `invitation_codes`, `ip_forbidden`, `user_ip_limit_login`, `config_documents`), `webhook_events`, `zim_leases`, PGMQ, `schema_migrations` | control DB | small/global/admin scans; `isBlocked` stays one query |
| `sync_heads`, `sync_changes` | per shard (in-DB triggers) | see §7 |
| statistics aggregates (`gateway/handlers/statistics.zig:32-40,71-73,107-108,145-147`) | fan-out all shards | sum counts/day buckets; per-shard top-N then merge; `messages⋈groups/users` (`message/persistence.zig:102-111`) cannot run cross-shard |

**Must co-locate** (single-shard atomicity): (1) messages + seq_conversations + conversations by `conversation_id`; (2) groups + group_members + group_requests by `group_id`; (3) rtc_meetings + rtc_participants + rtc_invites by `room_id`; (4) friends + blacks + friend_requests by pair key; (5) users + auth_tokens + user_commands by `user_id`; (6) tags + tag_members, work_moments + workmoment_reads by author `user_id`.

**What breaks / becomes a saga**: `user delete` (`user/persistence.zig:181-205`) touches the user shard, pair shards, conversation shards and control → ordered multi-shard fan-out (user-scoped rows first, `users` row last; no atomicity). Cross-shard JOINs (`friend/persistence.zig:119`, `group/persistence.zig:167`, `office/persistence.zig:121,147`, `message/persistence.zig:102`, admin block⋈users) must become app-side lookups or denormalized columns. Global `count()`, `getAllUserIDs`, search, `getByTelephone` become fan-outs (or a control-DB unique phone→user index).

## 5. Integration design in `src/zent_db.zig`
Keep `getDriver()`/`getClient()` as the **control/single-shard** accessors; add key-aware ones. Single-shard default: S = 1, every key routes to pool 0 — identical SQL and behaviour.
```zig
// zent_db.zig sketch (APIs verified in §2)
var g_pools: []*zent.sql_pool.ConnPool(zent.sql_postgres.PostgresDriver) = &.{};
var g_set: ?zent.shard.PoolSet(zent.sql_postgres.PostgresDriver) = null;
var g_router: ?zent.shard.StringShardRouter = null;     // FNV + optional pins
var g_rw: []zent.sql_read_write_pool.ReadWritePool(zent.sql_postgres.PostgresDriver) = &.{};
var g_bridges: []zent.sql_pool_metrics.Bridge = &.{};   // one per pool (stable ctx)
pub fn getDriverForKey(key: []const u8) !zent.sql_driver.Driver {
    if (g_set) |*set| return set.driverForKey(&g_router.?, key); // ShardUnavailable
    return g_pools[0].asDriver();                               // single-shard
}
pub fn getDriverForKeyRead(key: []const u8) !zent.sql_driver.Driver {
    if (g_rw.len == 0) return getDriverForKey(key);
    return g_rw[try g_router.?.route(key)].read();              // ReplicaUnavailable
}
pub fn clientForKey(key: []const u8, alloc: std.mem.Allocator) !ClientType {
    return zent.codegen.client.makeClient(schema_infos, alloc, try getDriverForKey(key));
}
pub fn beginTxForKey(key: []const u8) !TxClientType {
    // allocator MUST be zent_db.getAllocator() (Phase 86 rule, zent_db.zig:203-223)
    return zent.codegen.beginTxFromDriver(schema_infos, try getDriverForKey(key), getAllocator());
}
```
- Pass keys explicitly (no thread-local ambient routing: `sendInTx` needs `conversation_id`, group fan-out reads `group_members` by `group_id`, admin/statistics scan all shards). Fan-out uses `g_set.at(i).asDriver()` guarded by `isShardUnhealthy(i)` (since `at()` skips the circuit, `shard.zig:225-230`).
- `TxClient` + `LegacyExecAdapter` unchanged; the adapter's `drv = ztx.tx` runs on the routed shard's connection (`zent_db.zig:127-201`).
- `ReadWritePool` per shard: writes and `beginTxFromDriver` use `rw.write()` (primary); read DTOs use `getDriverForKeyRead`; call `rw.noteWrite()` after committed writes on that shard; `probeReplicas()` from crontask; read errors → `noteReplicaFailure(i)` via `readIndex()`.
- **Prerequisite**: legacy `db_postgres` reads of a domain must be migrated to zent key-routed drivers before its tables move to shards (message reads, most friend/group/user/office reads are still legacy). Phase 0 is this refactor.
- Error mapping: `ShardUnavailable` / `ReplicaUnavailable` → new `core.ErrorCode` (e.g. `shard_unavailable = 10145`); `/ready` (`gateway/handlers/health.zig:28-58`) probes every shard pool + zent pools and returns 503 if any shard fails; `/health` reports per-shard detail.
- Control DB: `db_postgres` keeps the control primary (shard 0 DSN by default); `ensureMigrations` loops control + every shard DSN, each with its own `schema_migrations`; refuse startup on cross-shard schema mismatch.

### Config schema (`config/config.yaml`, INI style)
```ini
[database]
host: localhost          # legacy single primary / control DB when sharding is on
port: 5432
name: zim
user: n0x
password: ""
max_conns: 20            # total budget; per shard = max_conns / (S+1) (min 2)
min_conns: 5
replica_dsn: ""          # Phase 1: e.g. "host=10.0.0.2 port=5432 dbname=zim user=zim password=..."; empty = off
read_sticky_ms: 1000
read_lsn_wait_ms: 0      # 200 once tested; 0 = sticky-only
on_replica_error: "fallback_primary"   # or fail | retry_other_replica
shards: ""               # Phase 2: comma-separated libpq conninfo strings; index = shard id; empty = single pool
control_dsn: ""          # optional separate control DB (default: [database] primary)
shard_pins: ""           # optional explicit pins "sg_hot=2,si_a_b=1" (router.assign)
circuit_failures: 3
circuit_cooldown_ms: 5000
```
Parse next to `config/service.zig:264-270`; `${ZIM_SHARDS}` etc. expand through existing `expandEnv` (`:23`). Keep `instances × (control max_conns + S × per-shard zent_max)` under PG `max_connections` (`BEST_PRACTICES.md:1206-1209`); size is restart-only.

### Observability
- One `Bridge` per pool; `/metrics` renders each with `writePrometheusLabeled(w, .{ .pool = "zent", .role = "primary"|"replica", .replica = i, .shard = k }, pool.stats())` (`pool_metrics.zig:150-166`), plus `shard_unhealthy_total` (`shard.zig:194`) and `replica_unhealthy_total` (`read_write_pool.zig:80`). Replace `writePrometheus(&aw, "zent", ...)` at `zent_db.zig:228`.
- Crontask timer (10s): `set.probeShards()` + `rw.probeReplicas()`; startup logs `shards=N replicas=M`; DB-error logs add `shard`/`role`.

### Tests / smokes / benchmarks / CI
1. Unit: key → index determinism, `EmptyShardKey`, `ShardUnavailable` after N failures + recovery via `probeShards`, `ReplicaUnavailable` under `.fail`, sticky window, mapping to `core.ErrorCode`, fan-out merge ordering.
2. Integration (3 PG databases created in CI, PG-gated like `IntegrationCtx`): send tx atomic on one shard; rollback leaves no orphan message; conversation list fan-out ordering; auth token route; pair-key friend accept/delete; user-delete saga; shard down → 503 while other keys work; replica stopped → `fallback_primary`; write-then-read with `lsn_wait_ms`.
3. Smokes: `scripts/ci.sh` [6/6] + `sdk_smoke` against 2-shard + 1-replica config in a new CI job; existing single-primary job unchanged (regression gate).
4. Benchmark: `scripts/load_test.py` at 1/2/4 shards, same host; report msg/s, p50/p99, `zent_pool_*{shard=...}`; expect ≈S× send throughput, flat-to-worse conversation-list latency (fan-out × S).

## 5a. Status — Phase 1a foundation shipped (Phase 126)

Done (default off; `replica_conninfo == ""` keeps today's primary-only path):
- `[database] replica_conninfo` (libpq conninfo for one streaming replica),
  `replica_sticky_ms` (1000), `replica_lsn_wait_ms` (0),
  `replica_on_error` (`fallback_primary` default; `fail` | `retry_other_replica`).
  Parsed in INI + legacy config paths; docker.yaml/env example documented.
- `src/zent_db.zig`: optional replica `ConnPool(PostgresDriver)` via
  `PostgresDriver.connect(alloc, conninfo)` + `ReadWritePool` (zent v0.99.5);
  non-fatal startup (unreachable replica logs `zent_replica_init_failed` and
  stays primary-only); `getReadDriver()`, `noteWrite()`, `replicaEnabled()`;
  labeled `zent_replica{role="replica",replica="0"}` metrics rendered by
  `prometheusText`; clean deinit.
- Test: default path `getReadDriver()` returns primary and executes `SELECT 1`
  (135→136 total tests).

Still to do before reads actually use replicas (Phase 1b): migrate chosen
read-only call sites to `getReadDriver()`, call `noteWrite()` after every
primary write that should arm the sticky window / LSN wait (message send,
conversation updates, office/friend/group writes), decide `lsn_wait_ms`
(default 0), `/ready` probe policy (`probeReplicas`), and a CI job with a real
streaming replica (PostgreSQL 17 primary:5434/replica:5433 as in zent's
integration-rw job). Cross-instance forceLogout/token parse stays on primary.

## 6. Phased rollout
- **Phase 0 — refactor, zero behaviour change**: key-aware accessors with S=1; thread explicit keys through message/conversation/group/friend/user/rtc persistence; convert legacy reads of Phase-2 tables to zent; per-pool metrics bridge. Gate: 132/132 tests, `ci.sh` 11 gates, benchmark parity.
- **Phase 1 — read replicas (single shard)**: `ReadWritePool` around the existing pool; route read-only endpoints (conversation list, message history, office reads, jssdk) via `getDriverForKeyRead`; keep auth_tokens/login on primary until `lsn_wait_ms` is validated (token cache 10s TTL; cross-instance forceLogout relies on fresh DB reads). `replica_dsn` empty by default. Gain: read endpoints scale.
- **Phase 2 — shard the message hot path**: messages + seq_conversations + conversations by `conversation_id`; `getByOwner*` fan-out; owner-keyed sync scopes fall back to `sinceTimestamp` (fields already exist, `handlers/conversation.zig:162`, `handlers/friend.zig:262,323`, `handlers/group.zig:391,523,575`) or fan-out merge. `shards = "dsn0,dsn1,..."`. Gain: send throughput ≈ S× (send tx touches one shard).
- **Phase 3 — shard the rest**: users/auth_tokens/collects/tags/office/third/bot by `user_id`; friends/blacks/requests pair key; groups by `group_id`; RTC by `room_id`; rewrite cross-shard JOINs and global counts; user-delete saga; statistics fan-out; admin/control tables stay on the control DB.
- **Phase 4 — operations**: rebalance/backfill tool (dual-write + copy; zent does not move rows), hot-key `assign` pins, per-shard backup loop (`scripts/backup.sh` per DSN), cluster smoke, runbook in `docs/deployment.md`.

**Rollback**: clear `replica_dsn` → reads return to primary; clear `shards` → single pool *after* backfilling shard data into the single DB (no automatic merge); keep the `zent_db` dual-path fallback (`getDriver() == null` → legacy). **Shard count is fixed per deployment**: FNV `% shard_count` reshuffles every key when S changes; resizing = new cluster + backfill.

**Expected capacity**: 3–5 shards → ≈3–5× write throughput for message send and group fan-out (single-shard tx), at the cost of fan-out reads (conversation list, friend/group lists, statistics) and a single control DB for auth verification (unless sharded), PGMQ, leases, LISTEN/NOTIFY. Measure before committing to S > 5.

## 7. Open questions / risks
1. **No cross-shard transaction**: user-delete cascade (and any cross-shard friend write if owner-sharded) becomes a best-effort saga; document partial states.
2. **No consistent hashing in zent**: `StringShardRouter` hashes `% shard_count`; virtual slots/slot→shard would be a zim wrapper or a zent ask. `assign` is a per-key in-memory map — fine for a few hot pins, not millions of conversations.
3. **Sync version log** (migrations 016/017): triggers run in the shard DB and key `sync_heads` by `owner_key`. `group_member` (group-keyed) works on the group shard, but `conversation` (owner-keyed, conv shard), `friend`/`black` (owner-keyed, pair shard) and `join_group` (user-keyed, group shard) scatter → per-shard version counters diverge. Needs timestamp fallback for owner-keyed scopes, a redesigned global version allocator, or keeping those tables unsharded initially.
4. **Legacy call sites**: ≈179 `db_postgres` sites + keyless `zent_db.getDriver()` calls; only zent-routed paths honour shards. Sharding a table before migrating its legacy readers silently reads the wrong DB.
5. **Control DB is a single point** (auth parseToken on cache miss, admin, PGMQ, leases, `ws_fanout` LISTEN/NOTIFY, migrations). PGMQ and NOTIFY are not sharded; control HA is a prerequisite for production sharding.
6. **Replica lag semantics**: sticky window is per shard-pool (any writer keeps all reads on primary for `sticky_ms`); `lsn_wait_ms` costs one WAL query per `noteWrite`. Cross-instance forceLogout / token-cache invalidation on a lagging replica is the riskiest read to move off primary.
7. **Error contract**: `ShardUnavailable` on an OpenIM endpoint — HTTP 200 + new errCode (current `sendFail`) vs HTTP 503; `/ready` should 503 if any shard fails. Needs a decision and client-side handling.
8. **Empty keys**: `route("")` → `EmptyShardKey`; fan-out helpers and every new key-routed call must guard empty `conversation_id`/`user_id`.
9. **Capacity claims unverified**: existing ~1.1–1.5k msg/s is same-host PG; the multi-shard gain must be measured with `load_test.py` before Phase 2 ships.
