# Roadmap

zim is usable as a **single-region, production-hardened IM backend** today.
This roadmap lists the work that is still required before a 1.0 claim, plus
explicit non-goals. It is intentionally honest: items marked *not started* have
not been validated, even if the code path exists.

Status values: **Done**, **In progress**, **Planned**, **Not started**,
**External / out of scope**.

## Release blockers for 1.0

| # | Item | Status | Why it matters | Exit criteria |
|---|------|--------|----------------|---------------|
| 1 | 24-hour soak qualification | Not started | The 10-minute soak only rules out fast leaks; RSS slope, FD growth, p99 drift and queue depth need a full window | `scripts/soak.sh` runs 24 h at target connection count, 0 HTTP/WS errors, RSS slope below budget, summary JSON archived as a release artifact |
| 2 | WAL-G / S3 restore drill | Not started | A backup that has never been restored is a hypothesis | Base backup + WAL archive to a real S3-compatible bucket, restore to a fresh instance, verify schema/row counts and application login; record timings in `docs/pitr.md` |
| 3 | LiveKit / RustFS / FCM / APNs credential-backed E2E | Not started | Code paths exist but real vendor credentials and media servers have not been exercised end-to-end | A real LiveKit room joins with two clients; RustFS upload/sign/access/download works; an offline push arrives through FCM and APNs; evidence recorded |
| 4 | External penetration test | Not started | Internal audit is not a substitute for adversarial testing of auth, RTC and admin | Third-party report with no open critical/high findings, or fixes verified by retest |
| 5 | Flutter Android/iOS release builds | Not started | CI runs `dart analyze` and tests, not signed native artifacts | Reproducible release builds for Android and iOS with signing, versioning and a documented release checklist |
| 6 | Dev-toolchain and dependency CVE process | In progress | Zig/zmodu/zent and the admin lockfile move; scanners are currently run manually | Pinned versions, scheduled `scripts/security-scan.sh` + `pnpm audit` runs, an owner and an SLA for upgrades; CI fails on critical advisories |

## Near-term hardening

| Item | Status | Notes |
|------|--------|-------|
| App-level per-IP limits for `/account/register`, `/account/code/verify`, `/account/password/reset` | Done (Phase 122) | Also covers `/account/code/send`; shared per-IP window `[auth] ip_rate_limit` (default 60) / `ip_rate_window_seconds` (default 60); overflow returns envelope errCode 429 "too many requests"; direct deployments fall back to the TCP peer address when no proxy headers are present |
| Configurable CORS allowlist | Done (Phase 122) | `[gateway] cors_origins` (`"*"` default or comma-separated exact origins); allowlist mode reflects only matching `Origin` + `Vary: Origin` and answers other preflights with HTTP 403 |
| Admin UI credential handling | Done (Phase 121) | Backend admin gate is token-only (`X-Admin-Secret` deprecated/ignored); the bundled admin panel logs in via `/admin/login` and stores only the admin token — no client-side secret |
| Token revocation without the 10 s cache window | Planned | `forceLogout` is immediate; direct DB deletion can lag ≤10 s |
| `open-im-chat` admin parity | In progress | zim implements a subset (blocks, registration, versions, defaults, notification accounts). Full chat-service parity is a separate product surface |
| Multipart / chunked object upload | Done | Server: part_size/initiate/auth_sign(parts)/complete/abort verified against RustFS E2E. Client (zim_sdk): >5MiB files use multipart (part_size→initiate→part PUTs→complete, abort on failure); small files keep single PUT |
| WS client event wiring (recall/read/friend/group) | In progress | Backend notifications exist; the bundled Flutter app still needs complete event wiring |
| FCM/APNs production templates | Planned | Add provider-specific setup docs and opt-in integration tests with secrets |

## RTC and media

| Item | Status | Notes |
|------|--------|-------|
| Meeting control plane | Done | 22 endpoints, persisted rooms/participants, host authz, 1004 fanout, SFU token/webhook |
| LiveKit media-plane integration | Backend verified | Fake-SFU harness in CI (token mint/verify + Twirp shapes + signed webhook→1004 relay, ci.sh [11/11]); a real LiveKit deployment + client call UI remain operator/frontend work |
| Bundled SFU / media server | External | zim does not ship an SFU; use LiveKit or another provider |
| E2EE media | External | Not implemented; rely on the media server and transport security |
| Recording pipeline | Planned | Control endpoints exist; storage/lifecycle of recordings is deployment-specific |

## Scale and availability

| Item | Status | Notes |
|------|--------|-------|
| Cross-replica WS fanout | Done | PostgreSQL `LISTEN/NOTIFY`, origin deduplication, two-instance CI smoke |
| PostgreSQL sharding by `conversation_id` + read replicas | Design done | Verified integration plan for zent v0.99.5 `StringShardRouter`/`PoolSet` + `ReadWritePool`: [zent-sharding-plan.md](zent-sharding-plan.md); implementation not started (single primary default unchanged). 40-thread local ceiling ~1.78k msg/s confirms the single-PG bound |
| Singleton cron leases | Done | `zim_leases`, crash recovery |
| Multi-region topology | Not started | Design in [multi-region.md](multi-region.md); single writer now, no cross-region fanout or read/write splitting |
| Real-time online-status fanout across replicas | Planned | 2005 subscriptions are process-local; cross-replica status is read from the table, not pushed |
| Load shedding / admission control tuning | In progress | Module bulkheads and `max_qps` exist; per-tenant budgets are not modeled |
| Multi-tenancy (enterprise/WeCom-like tenants) | Design done (future extension) | Design in [multi-tenancy-plan.md](multi-tenancy-plan.md): current zim is single-tenant; plan covers Tenant control plane, auth/domain/JWT tid, data-model/RLS/shard/silo, all runtime components and phased rollout; implementation not started |

## Protocol and compatibility

| Item | Status | Notes |
|------|--------|-------|
| OpenIM HTTP/WS core contracts | Done | 238 routes, 1001–1007, 2001–2005, 2100/2101, gzip/GOB, `?v=` handshake |
| Official `openim-sdk-core` E2E in CI | Planned | Local cross-validation passed; CI currently uses the bundled Zig SDK and Flutter `zim_sdk` |
| Full OpenIM proto coverage audit | In progress | Track missing fields/endpoints against the pinned upstream protos per release |
| GOB edge-case parity | In progress | Unknown-frame handling and compression behavior are covered by smoke tests; add more negative cases |

## Frontend

| Item | Status | Notes |
|------|--------|-------|
| `chat_logic` decomposition | Done | Split into send/display/history/mention mixins |
| Contract/unit tests in `zim_sdk` | Done | Message model, push codec, HTTP client, media upload, RTC signal |
| Real backend E2E | Done | `backend_integration_test.dart` in CI |
| OSS client credentials | Done | OAuth client IDs, AMap keys and release signing are build-time/env injected; no demo credentials in source; third-party login hidden when unconfigured (H-4) |
| Quickstart / server-address docs | Done | `ui/zimapp/QUICKSTART.md` documents zim `:10000`/`:10001`, the Server Config page and optional integrations |
| Native release/signing | Not started | See blocker #5; Android signing is now opt-in via `android/key.properties` |
| Design-system coverage documentation | In progress | See [flutter-ui.md](flutter-ui.md) and [flutter-feature-map.md](flutter-feature-map.md) |

## Explicit non-goals

The following are **not** planned as part of zim's core scope:

- Bundling an SFU or TURN service. RTC media is delegated to an external
  provider; zim owns meeting state, authorization and signalling.
- Reimplementing every `open-im-chat` business API. The IM server is the
  product boundary; admin parity is prioritized by operator demand.
- Cross-region active-active writes. The design is single-writer with regional
  read paths and explicit failover.
- Supporting the legacy Go data plane at runtime. Go code in `_ref/` is
  reference-only; the backend must stay 100% Zig.

## How items move

1. An item gets a design note under `docs/` if it changes architecture,
   protocols or deployment.
2. A PR implements it with tests; CI must be green.
3. The README/CHANGELOG/docs index are updated, and this table changes status.
4. Evidence (soak JSON, restore log, penetration-test report, CI run) is linked
   from the item or the release notes.

See [CONTRIBUTING.md](../CONTRIBUTING.md) for the workflow and
[docs/README.md](README.md) for the document index.
