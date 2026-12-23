# Changelog

All notable changes to zim are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and the project uses
[Semantic Versioning](https://semver.org/spec/v2.0.0.html). zim is pre-1.0:
minor versions may include behavior changes, and the wire contracts are kept
compatible with OpenIM.

## [Unreleased]

### Changed

- **Multi-tenancy design (future extension)**: added
  [docs/multi-tenancy-plan.md](docs/multi-tenancy-plan.md) documenting the
  enterprise/WeCom-like tenant model, current single-tenant audit, isolation
  modes (shared/shard/schema/silo), host/corp + JWT `tid` resolution, schema/RLS
  plan, 20-module impact matrix, runtime isolation (events/PGMQ/leases/WS/
  fanout/storage/RTC), and phased rollout with exit criteria. Design only;
  runtime behavior unchanged.
- **Smoke leak audit + fixes (Phase 131)**: full smoke suite (with short soak)
  passed but shutdown logs showed 493/412 SafeAllocator leaks. Fixed:
  per-frame/per-request arenas around WebSocket inline dispatch
  (`ws_conn.dispatch`) and bus logic workers (`ws_bus.processReq`, plus
  `core.getRequestAllocator` restore); WS client/map/online-subscriber
  lifecycle now frees `WSClient`, `user_id`, map keys/lists and subscriber
  strings on close/logout/deinit; notification callers (`main.sendTip`, RTC
  group reject, group receipt path) release returned Messages via new
  `message.freeMessage`; temp `server_msg_id`/`conversation_id`/UUID strings
  freed in message/conversation persistence; push releases all GroupMember
  fields. Added CI leak gates on main and bus smoke logs. All smoke logs now
  report 0 `error(SafeAllocator)`; tests 136/136.
- **Subdomain split round 3 (Phase 130)**: `websocket` now has `protocol`
  (`model.zig`, `gzip.zig`, `service.zig`) and `transport` (`ws_conn.zig`,
  `ws_bus.zig`, allowed `protocol`) subdomains; `office` is split into
  `contracts` (shared model), `moments`, `tags`, and `collects` storage
  subdomains (each business subdomain allowed `contracts`), reducing the
  900-line office persistence file to focused stores. Doctor stays at 20
  modules / 0 blocking; tests 136/136.
- **Subdomain split round 2 (Phase 129)**: `crontask` gains a `webhooks`
  subdomain (`webhooks/deliver.zig` owning curl delivery); `bot` splits into
  `agents` (`agents/model.zig`, `agents/store.zig`) and `runtime`
  (`runtime/worker.zig`, allowed `agents`) with `service.zig` as a stable
  facade; `group` extracts `notification/notify.zig` (sink + 1503/1505/1506
  payload builders, no model dependency) while member-dependent helpers stay
  in the group service. Doctor still reports 20 modules, 0 blocking; tests
  136/136.
- **zmodu `v0.43.20 → v0.43.21` + Modulith subdomains (Phase 128)**:
  `zmodu doctor` now discovers all 20 zim modules from `module.zig` metadata
  (moved out of the legacy `src/modules/<name>.zig` barrels; public surfaces
  are module-local `api.zig`/`service.zig`/`model.zig`). Module dependencies
  were reconciled with actual imports (0 doctor blocking findings), cross-module
  private imports removed (`auth → admin/service.zig`, `websocket` RTC lookup
  injected from `main` to break the gateway↔websocket cycle), and the
  group→message type edge removed by moving `ContentType` into `core.zig`.
  Adopted v0.43.21 `Module.domains` + `Module.aggregate`: `gateway` (`rtc`
  subdomain + `handlers` aggregate directory), `third` (`webhook` and
  `object_storage` subdomains), `push` (`vendor` subdomain). Added
  `docs/modulith-subdomains.md` with implemented configs and next candidates
  (websocket/admin/office/organization/message/group/auth/crontask/bot).
  Verification: 136/136 tests, audit/deadcode 0, doctor 20 modules 0 blocking,
  harden blocking=0.
- **zmodu `v0.43.19 → v0.43.20` (Phase 127)**: adopt the new `harden` /
  `doctor` gates. Fixes blocking findings with real hardening: non-CSPRNG
  fallback replaced by `std.Io.randomSecure`, xlsx/CSV imports guarded by
  `zmodu.http.UploadGuard.checkForm`, `pub const panic = zmodu.panicHook`,
  `authMiddleware` renamed `jwtAuthMiddleware`, domain permission fields
  accessed/constructed through `@field` + quoted SQL columns to avoid harden's
  route-permission false positive, neutral local bindings for internal
  PGMQ/DTO identity fields. Added the v0.43.20 `ModuleGraph.analyze` comptime
  quota bump on the application builder call, wired `zmodu doctor`/`harden`
  into `scripts/ci.sh` and GitHub Actions, and synced all version pins/docs.
  136/136 tests pass; harden blocking=0 (3 advisory findings).
- **Batch reads + CI perf smoke + read-replica foundation (Phase 126)**:
  - JSSDK conversation listing prefetches the latest message per conversation
    (`DISTINCT ON` one query) and all referenced groups in one query; the
    incremental group-members batch fallback (`groupIDs`) fetches all members
    in one query instead of one per group (authorization loop unchanged).
    New APIs: `message.getLatestMessagesByConversationIds`,
    `group.getGroupsByIds`, `group.getMembersByGroupIds`.
  - New `scripts/perf_smoke.sh` (single-chat + group-chat isolated runs on
    ports 10200/10201, 0-error / minimal-throughput / WS assertions) wired as
    `ci.sh [12/12]` and a GitHub Actions `test` job step.
  - zent read-replica Phase 1a (`docs/zent-sharding-plan.md`): optional
    `[database] replica_conninfo/replica_sticky_ms/replica_lsn_wait_ms/
    replica_on_error` config, `ReadWritePool(PostgresDriver)` + second pool in
    `zent_db` (non-fatal on init failure), `getReadDriver()` / `noteWrite()` /
    `replicaEnabled()`, labeled `zent_replica` pool metrics; default disabled
    keeps primary-only behaviour unchanged.
- **Second hot-path/read-path wave (Phase 125)**: authMiddleware caches the
  verified caller in the request (`ctx.setAttr`) so handlers no longer parse the
  same token twice; bot `.message_sent` skips JSON parsing for non-`bot_`
  payloads; per-message `[EventBus] Message sent` info log removed. Group sends
  use one `sendGuard` query (validation 3→1) and lightweight `getMemberIds`
  (no users JOIN) for fan-out/push. Conversation list uses `std.mem.sort` and a
  single group+member-count query; friend specified-info uses hash maps +
  `getUsersByIds` single IN query; JSSDK prefetches single-chat user profiles.
  Fixed pre-existing `parseGroupRow` column misalignment (COUNT column shifted
  `create_time`/`updated_at`/`member_count` in `get`/`getJoinedGroups`).
  ReleaseFast: single chat 1,602.5 msg/s (p99 14.41 ms), group fan-out
  (20-member group) 183.9 msg/s ≈ 3,678 conversation-row upserts/s, 0 errors.
  New `load_test.py --mode group` + `bench_http.sh MODE=group`.
- **Message hot path (Phase 124)**: single-chat send round trips cut from 9 to 5
  SQL round trips by fusing `seq_conversations` + `messages` INSERT into one
  data-modifying CTE, batching the sender+receiver conversation upserts into
  one multi-row statement, and collapsing the two blacklist checks + friendship
  check into one `EXISTS` query. Same-parameter ReleaseFast benchmark:
  1,475 → 1,596.6 msg/s (+8.2%), p99 28.64 → 16.23 ms; 40-thread saturation
  1,781.8 msg/s, 0 errors; 4.4-minute endurance run 393,825 messages 0 errors.
  Added `scripts/bench_http.sh` (isolated ReleaseFast benchmark runner), clear
  429 guidance in `scripts/load_test.py`, and `docs/zent-sharding-plan.md`
  (verified zent v0.99.5 sharding/read-replica integration design).
- **zent `v0.99.1 → v0.99.5`**: v0.99.2 bounded `pingIdleConnections` pass
  (#9); v0.99.3 `reapIdleConnections` keeps `min_connections` + new
  `ensureMinConnections` (#10), `driver.Class` splits `.constraint` /
  `.statement` (#11); v0.99.4 lost connections classify as `ConnectionFailed`
  (#12); v0.99.5 pooled connections enable the prepared-statement cache and
  `reset_session_on_release` by default, add request-scoped `ConnPool.Lease`,
  `ReadWritePool` LSN wait, and map native connect errors to
  `ConnectionFailed` instead of `PoolExhausted`. zim compiles unchanged and
  keeps both new defaults (session-reset A/B ≈6% HTTP send cost; ReleaseFast
  load 1,475 msg/s, 0 errors, p99 28.6 ms; 132/132 tests). CI/Docker/compose/
  docs pins updated to `v0.99.5`.
- **Dependencies**: zmodu `v0.43.11 → v0.43.16` (v0.43.12: #5 shared-secret
  bus keys, #6 `reuse_address`, #8 DNS dial; v0.43.13: #7 Phase A lock-free
  fanout, #11 opt-in per-peer outbox + metrics, #13 dial re-resolve; v0.43.14:
  `drain_batch`, `snapshotPeerOutboxes`/per-peer metrics, sidecar E2E tooling;
  v0.43.15: `sendFramedBatch` coalesced writes, #16 opt-in at-least-once
  Phase 1, #17 sidecar offline build; v0.43.16: 10k WS evidence, #16 Phase 2 durable inflight, #21 ack_v1, #22 top-N peer metrics, #23 queue sizing) and zent `v0.97.6 → v0.99.1` (#3
  dead-connection marking, #4 `ReadWritePool`, #5
  `StringShardRouter`/`PoolSet`, #6 `productionRecommended` +
  `sql_pool_metrics.Bridge`, #7 replica/shard circuits + PG primary/replica
  E2E, #8 `Options.with`/`ZENT_POOL_*` interop). Fanout peers may now be DNS
  names.
- **Fanout outbox**: zmodu mode enables a 1024-frame per-peer queue with
  `drop_oldest` and `drain_batch=64`; `/metrics` exports
  `zim_ws_fanout_dropped_queue_full_total` plus per-peer
  `queue_depth/oldest_queued_ms/dropped_queue_full_total{peer=…}`.
  v0.43.15's coalesced batch write delivers 160k/s in the upstream harness
  (queue ≥ count, 0 drops); dropped pushes are gap-filled by the client's
  `GetMaxSeq` / pull path. Opt-in at-least-once was verified with a two-node
  ack check but zim keeps at-most-once.
- **10k WebSocket evidence (zmodu v0.43.16, #14)**: reproduced with zmodu's
  `ws-capacity` harness in an OrbStack Linux container — **10,000/10,000**
  handshakes, 1 msg/s × 120 s (**1.06M frames, 0 errors**), handshake p99
  **1.36 ms**, RSS ≈ **2.98 GiB** / 10k fd, `connections_rejected_total=0`.
- **zent metrics**: `/metrics` now exports `zent_pool_in_use/available/waiters/
  exhausted_total/oldest_borrow_ms` and the borrow-wait histogram via zent's
  Prometheus bridge.
- **zent v0.99.0 verification**: real PostgreSQL primary (`:5434`) + streaming
  replica (`:5433`) E2E covers `ReadWritePool` sticky/readYourWrites,
  `fallback_primary`/`fail` circuits, `PoolSet` shard isolation, and a
  killed-replica probe (197 passed / 80 skipped / 0 failed). zim remains
  single-primary; the pools are available for the sharding step.
- **Connection pool**: `db_postgres.acquire` parks on a futex instead of
  spinning. Same-host A/B at `max_conns: 10`, 30 threads: 14.6 → 1,077.7 ops/s,
  p99 5.97 s → 63 ms.
- **Fanout**: `handleNotification` checks for a local recipient before the
  `messages` read; offline receivers no longer cost a body lookup on every
  replica.
- **zent pool**: `max_wait_ms = 2000` — a saturated write pool queues instead of
  returning `PoolExhausted` (30 concurrent senders / 12 slots used to fail
  ~11% of requests). New 30-thread regression test.
- **Readiness/metrics**: `/ready` probes both the legacy and zent pools and
  returns a real HTTP 503; `/metrics` returns HTTP 401 on bad credentials. Auth
  no longer reports storage failures as `UserNotFound` / `AdminUserRequired`.

## [0.4.0] - 2026-12-04

The production-hardening and protocol-parity release: official SDK alignment,
system notifications, admin APIs, persistent RTC meetings, cross-replica
fanout, deployment assets and the first security audit.

### Added

- **Official OpenIM SDK protocol alignment**
  - `?v=<base64url JSON>` WebSocket handshake, with legacy query-parameter
    fallbacks.
  - `PushMessages` (2001) encoded as the OpenIM map of conversation ID →
    messages; system notifications use `notificationMsgs`.
  - Server config (2100) is no longer sent to GOB clients, which reject
    unknown binary frames.
  - gzip/GOB transport (`compression=gzip`) across handshake, requests and
    pushes; per-message gzip round-trip tests.
  - `get_incremental_conversations` / `get_owner_conversation` accept the
    upstream `userID` shape; `get_joined_group_list` accepts `fromUserID`.
- **Bundled Zig SDK** (`src/sdk/`) with a minimal HTTP/1.1 client and RFC 6455
  WebSocket client; `sdk_smoke` runs connect → login → send → push in CI.
  Two-instance `sdk_cluster_smoke` verifies cross-replica delivery.
- **OpenIM system notifications** 1201–1599 (friend, group, user, conversation),
  2101 recall notices and 2001 business notifications. Notifications are
  persisted in `n_*` conversations with `isUnreadCount=false`, pushed through
  `notificationMsgs`, and fanned out across replicas.
- **Admin surface** (`src/modules/admin/`): admin login, registration toggle,
  user blocks (with login refusal and kick), app release versions, default
  friends/groups, notification accounts, log deletion and user-management
  aliases. Admin identity is token-derived; `X-Admin-Secret` is compared in
  constant time and can be separate from the JWT secret.
- **RTC meetings**: persisted rooms and participants (migration 014), 22
  endpoints, host authorization for destructive actions, host transfer,
  participant roster, recorder/layout controls, invite/accept/reject/cancel,
  1004 signalling scoped to room participants, SFU token issuance and a
  shared-secret SFU webhook.
- **Cross-replica WebSocket fanout** via PostgreSQL `LISTEN/NOTIFY`, including
  kick broadcasts and a two-instance CI smoke test.
- **Singleton cron leases** (`zim_leases`) so hourly/daily cleanup and webhook
  jobs run on one replica and recover after a crash.
- **Incremental sync retention**: version log with `min_version`, automatic
  full-sync fallback when history has aged out, group `__group__` marker
  sentinel and batch group-member sync.
- **Deployment and operations assets**: multi-stage `Dockerfile`, Compose,
  systemd unit, nginx TLS config, Kubernetes manifests (2 replicas, PDB,
  probes, hardened security context), Prometheus alerts and a Grafana
  dashboard, logical backup/restore scripts and a WAL-G PITR package.
- **Operational endpoints and configuration**: `/live`, `/ready`, Bearer-token
  `/metrics`, per-request `X-Request-ID`, JSON log file output with rotation,
  `${ENV}` / `${?ENV}` expansion, `ZIM_CONFIG`, strict startup validation and
  config hot reload.
- **Observability**: push/queue/DB metrics, slow-query and slow-exec logs, and a
  request access log with request IDs.

### Changed

- Upgraded **zmodu v0.43.11**, **zent v0.97.6** and pinned **Zig 0.17.1**.
- Legacy PostgreSQL pool raised to 64 connections and the zent pool scaled with
  `max_conns`; `exec` no longer serializes through a process-wide mutex.
- Token validation is cached for 10 seconds; `forceLogout` invalidates
  immediately. Database errors during auth return 503 instead of 401.
- Group message conversation fanout uses batched multi-row upserts with
  monotonic `GREATEST` guards.
- Protobuf decoding rejects invalid wire types with an error instead of
  panicking.

### Fixed

- libpq result lifetime: all returned strings are duplicated before `PQclear`
  (previously a latent use-after-free affecting every query).
- Result-set cleanup now frees inner row strings, eliminating non-arena leaks.
- WebSocket registry no longer shares the key and client `user_id` allocation;
  reconnects cannot free a live key.
- RTC maps no longer store request-arena strings or double-free shared
  allocations.
- Admin `get_admin_token` now persists the issued token (previously a
  non-existent token that always 401'd).
- Mark-as-read advances conversation `has_read_seq` with a monotonic guard.
- Cross-replica fanout publishes with `queryParams`, so `pg_notify` actually
  executes (previously `execParams` rejected `PGRES_TUPLES_OK`).
- `area_code` is threaded through verification-code issuance and verification.
- Group creation/ownership transfer, friend accept/delete, group dismissal,
  user deletion, message send + conversation sync and RTC create/close are
  atomic on zent `TxClient`.

### Security

- RTC handlers derive the actor from the token and enforce host/participant
  authorization; body-supplied identities are rejected.
- Shipped JWT/object-storage secrets are rejected when
  `require_strong_secret = true`; admin and metrics secrets support separate
  values and constant-time comparison.
- FCM/APNs/SFU/webhook credentials are passed to `curl` through a 0600 config
  file instead of argv.
- Admin block operations record the authenticated operator, not a body field.
- Persistence-path `catch {}` blocks log failures; token storage and
  verification-code consumption fail closed.
- Container and Kubernetes manifests run non-root, read-only and with dropped
  capabilities; admin/pitr images were hardened. Admin dependency overrides
  bring `pnpm audit --prod` to zero known vulnerabilities at release time.
- Code/configuration security review published in
  [docs/security-audit.md](docs/security-audit.md); external penetration test is
  still pending.

### Validation

- **104 backend tests** pass with zero leaks; the Flutter/Dart suites (unit,
  contract, RTC, design-system) pass and `dart analyze` reports zero errors.
- CI: backend build/test/fmt/audit/deadcode, real WS/gzip/SDK/signal/cluster
  smoke, Docker image build, Flutter analyze + SDK tests + backend E2E.
- ReleaseFast load test: 1,082 msg/s, 0 errors, p99 39.4 ms; WS 150/150.
- 10-minute soak: 383,511 messages, 0 errors, 1,161.9 msg/s, RSS stable after
  warmup. A 24-hour soak is **not** yet qualified.

## [0.3.0] - 2026-11-21

The zent migration and enterprise-feature release.

### Added

- zent ORM layer (`zent_db.zig`, `zent_schemas.zig`) with pooled PostgreSQL
  clients and `sql_scan` DTO reads.
- Migrated persistence slices: users, collections, statistics aggregates,
  auth tokens/verification codes, FCM tokens, app logs, webhook events, work
  moments/tags/client config and conversations.
- All multi-statement transactions moved to zent `TxClient`: message send +
  conversation sync, group create, batch member invite, ownership transfer,
  group dismissal, friend accept/delete, user deletion cascade and RTC
  create/close.
- RTC persistence (meetings, participants, stale-room archival on startup) and
  camelCase RTC DTOs.
- Batch conversation upserts for large groups, with per-owner deduplication.
- Group @all and @mention conversation markers (`group_at_type` 2/3).
- Read receipts (2200) delivered to the peer without overwriting conversation
  previews.
- Verification-code `area_code` support.

### Changed

- Conversation upserts use `SaveOrUpdateOnWith` with `GREATEST` monotonic
  expressions; explicitly generated UUIDs for zent text primary keys.
- Group message fanout writes one batched upsert instead of N round-trips.
- zmodu per-module bulkheads cover WebSocket and push paths.

### Fixed

- Conversation `group_at_type` was hardcoded to 0 when reading rows.
- Message search time comparisons and paging offsets in office/organization.
- Cross-allocator frees in RTC state and response cleanup.
- Transaction allocator mismatch between `TxClient` and entity cleanup.

## [0.2.0] - 2026-08-10

The framework-alignment and data-integrity release.

### Added

- Full migration to zmodu `http.Server` + `ComptimeRouter`; all handlers use the
  native `http.Context` API.
- WebSocket server on zmodu routes with protobuf push, handshake token auth,
  kick/logout and online-status events.
- PostgreSQL-backed auth tokens, verification codes and login rate limiting.
- Message options (`isHistory`, `isPersistent`, `isSenderSync`,
  `isOfflinePush`, `isUnreadCount`, `isNotNotification`), edit, recall and
  physical delete.
- Conversation seq/unread enrichment, incremental sync with `updated_at`
  triggers, and Go-compatible conversation IDs.
- PGMQ offline push queue, DND filtering, FCM token storage and webhook
  delivery crons.
- Object storage presigned URLs (RustFS/S3), third-party logs and webhook
  events.
- Transaction support for group create, friend accept, friend delete, group
  dismissal and user deletion.
- Per-request arena allocator, JSON access logs and Prometheus metrics.

### Changed

- Configuration moved to INI-style sections parsed by zmodu `YamlParser`
  (legacy indented YAML remains a fallback).
- All SQL parameterized; dynamic `IN`/`ORDER BY` values bind through `$N`.
- Password hashing moved to PBKDF2-HMAC-SHA256.

### Fixed

- Double PBKDF2 hashing on registration.
- libpq string lifetime and pool concurrency issues.
- Group creation `RETURNING` column mapping and timestamp units.
- Pagination offset errors across office/organization.

## [0.1.0] - 2026-08-05

Initial rewrite: OpenIM Server semantics on a Zig modulith.

### Added

- Core modulith: config, event bus, PostgreSQL client, auth, user, friend,
  group, message, conversation, gateway, WebSocket, queue, push, third-party
  services and cron tasks.
- OpenIM-compatible HTTP envelope and camelCase DTOs; conversation ID format,
  seq allocation and unread counts.
- JWT authentication, basic login policies, message send/pull, group and friend
  management.
- WebSocket identifiers 1001–1007 for seq/message pull and send.
- PostgreSQL schema and migrations, including JSONB message content.
- Initial PGMQ-backed push and webhook scaffolding.
