<div align="center">

# zim

**An OpenIM-compatible instant-messaging server, rewritten in Zig.**

One process · PostgreSQL only · OpenIM wire contracts · official SDK E2E · production hardening

[![CI](https://github.com/chy3xyz/zim/actions/workflows/ci.yml/badge.svg)](https://github.com/chy3xyz/zim/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
[![Zig 0.17.1](https://img.shields.io/badge/zig-0.17.1-orange.svg)](https://ziglang.org)
[![PostgreSQL 14+](https://img.shields.io/badge/postgresql-14%2B-336791.svg)](https://www.postgresql.org)
[![Docs](https://img.shields.io/badge/docs-index-2ea44f.svg)](docs/README.md)

[English](README.md) · [简体中文](README_CN.md)

</div>

## What is zim?

zim is a from-scratch reimplementation of the [OpenIM Server](https://github.com/openimsdk/open-im-server)
in Zig. The original deployment runs 10+ Go microservices on MongoDB, Redis and
Kafka. zim collapses that into a **single modulith binary** backed by
**PostgreSQL** (JSONB, `LISTEN/NOTIFY`, optional PGMQ), while keeping the OpenIM
HTTP and WebSocket wire contracts so existing SDKs and clients keep working.

The backend is **100% Zig** (CI rejects `.go` files), with 19 modules, 238 HTTP
route registrations, 104 backend tests, and end-to-end tests that drive a real
server over HTTP and WebSocket.

> **Status:** pre-1.0. The single-region IM path is production-hardened, but a
> 24-hour soak, an off-site WAL-G/S3 restore drill and an external penetration
> test are still open. See [docs/ROADMAP.md](docs/ROADMAP.md).

## Why zim?

- **One process, one database.** No MongoDB, Redis or Kafka to operate. JSONB
  replaces document storage, `LISTEN/NOTIFY` replaces the cross-node bus, and
  PGMQ (optional) replaces the offline queue.
- **Wire compatibility, not a lookalike.** OpenIM request/response envelopes,
  camelCase DTOs, conversation IDs, seq semantics, the `?v=` WebSocket
  handshake, protobuf push frames and gzip/GOB transport are all implemented.
- **Tested against real clients.** The bundled Zig SDK runs send/receive E2E in
  CI; the Flutter `zim_sdk` runs a full register → login → friend → message →
  sync → read-receipt flow against a live backend. The official
  `openim-sdk-core` (Go) has also passed the same connect/send/push path in
  local cross-validation.
- **Production defaults.** Environment-expanded configuration with strict
  startup validation, strong-secret gates, login/WS rate limits, CSP and
  security headers, request IDs, `/live` `/ready` `/health` `/metrics`,
  JSON logs with rotation, Docker/systemd/nginx/k8s assets, logical backups
  and a WAL-G PITR package.
- **Safe under concurrency.** Every multi-statement write runs on zent's
  `TxClient` when the ORM layer is available (legacy `db_postgres.Tx` remains
  the fallback): message send + conversation sync, group create/invite/
  transfer/dismiss, friend accept/delete, user-deletion cascade, RTC create/
  close/cancel/end. Typed conversation upserts use `GREATEST` monotonic
  expressions; request-scoped arenas and a leak-checked test suite keep memory
  ownership explicit.
- **Scales horizontally without sticky sessions.** Cross-replica WebSocket
  fanout over PostgreSQL `LISTEN/NOTIFY`, singleton cron leases, and a
  token-validation cache.

## Feature matrix

| Area | What you get | Status |
|------|--------------|--------|
| Core IM | Users, profiles, search, online status; friend requests, remarks, blacklist; groups with owner/admin roles, mute, join approval, @all and @mention markers; conversations, seq and unread counts | Stable |
| Messaging | Text, image, audio, video, file, merge, card, location, quote, custom, typing, custom emoji; edit, recall, delete; read receipts; 64 KB limit; content-type filtering | Stable |
| Sync | Seq-based pull (WS 1001–1007), incremental friend/group/conversation sync, retained version log with automatic full-sync fallback, group marker sentinel, batch member sync | Stable |
| Notifications | OpenIM system-notification range 1201–1599 (friend/group/user/conversation events), 2101 recall notices, business notifications 2001, dedicated `n_*` conversations that do not pollute unread badges | Stable |
| Realtime transport | WebSocket protobuf, gzip/GOB, `?v=` handshake, push map 2001, kick 2002, logout 2003, background 2004, online-status subscription 2005, server config 2100 | Stable |
| RTC meetings | 22 endpoints: create/join/leave/close/info/list, participants, mute/video, kick, host transfer, layout, recording, invite/accept/reject/cancel, 1004 signalling, SFU token + webhook (LiveKit) | Control plane stable; media server external |
| Enterprise | Work moments, tags, collections; organization departments, members and import; admin console APIs (registration toggle, user blocks, app versions, default friends/groups, notification accounts) | Stable; open-im-chat parity is a subset |
| Storage & push | S3/RustFS presigned upload, FCM and APNs vendor delivery, PGMQ offline queue, DND suppression | Implemented; vendor credentials required |
| Callbacks | Synchronous `BeforeSendMsg` hook (allow / reject / rewrite) and the full after-event webhook matrix | Stable |
| Operations | JSON access/error/slow-query logs with rotation, Prometheus metrics, config hot reload, cleanup crons, lease-based singleton jobs, backup/restore and PITR toolkit | Stable |
| Scale | Multi-replica WebSocket fanout, singleton task election, no sticky-session dependency; single-region topology | Stable; multi-region is design-only |

## Architecture

```mermaid
flowchart LR
  C["Flutter / Expo / Web<br/>OpenIM SDKs"]

  subgraph ZIM["zim — one Zig process"]
    direction TB
    GW["gateway<br/>HTTP :10000 · 238 routes"]
    WS["websocket<br/>WS :10001 · protobuf · gzip"]
    IM["auth · user · friend · group<br/>message · conversation"]
    ENT["office · organization · admin"]
    SUP["push · queue · third · crontask"]
    INF["db_postgres · event_bus · config"]
    FAN["ws_fanout"]
  end

  PG[("PostgreSQL<br/>JSONB · LISTEN/NOTIFY<br/>PGMQ optional")]
  S3[("S3 / RustFS")]
  V["FCM / APNs"]

  C -->|HTTP JSON| GW
  C <-->|WebSocket| WS
  GW --> IM
  GW --> ENT
  WS --> SUP
  WS --> FAN
  IM --> INF
  ENT --> INF
  SUP --> INF
  FAN --> PG
  INF --> PG
  SUP --> PG
  SUP --> S3
  SUP --> V
```

### Modules

| Layer | Modules |
|-------|---------|
| Core | `config` (INI/YAML, `${ENV}` expansion, hot reload), `event_bus` (typed sync/async bus), `db_postgres` (libpq pool, transactions, migrations) |
| IM | `auth` (JWT, token store, 7 login policies, verification codes), `user`, `friend`, `group`, `message`, `conversation` |
| Enterprise | `office` (work moments, tags, collections), `organization` (departments, members, import), `admin` (admin login, blocks, app versions, defaults) |
| Transport | `gateway` (HTTP server, routing, auth/CORS/security middleware), `websocket` (OpenIM realtime protocol), `ws_fanout` (cross-replica push) |
| Delivery | `push` (online WS + offline queue + FCM/APNs), `queue` (PGMQ), `third` (S3 presign, device tokens, logs, webhook queue) |
| Ops | `crontask` (cleanup, webhook delivery, retention, leases, config polling) |

The ORM layer lives in `src/zent_schemas.zig` / `src/zent_db.zig` rather than as
an app module. See [docs/modulith-architecture.md](docs/modulith-architecture.md)
and [docs/zent-migration.md](docs/zent-migration.md).

## Quick start

**Prerequisites:** Zig **0.17.1**, PostgreSQL **14+** (tested on 16–18), libpq
headers, and the two path dependencies.

```bash
# 1. Clone zim and its path dependencies (layout required by build.zig.zon)
git clone https://github.com/chy3xyz/zim.git
cd zim
mkdir -p ../zig_ws
git clone --branch v0.43.12 https://github.com/chy3xyz/zmodu.git ../zig_ws/zigmodu
git clone --branch snap-2026-12-09  https://github.com/chy3xyz/zent.git  ../zig_ws/zent

# 2. Create the database and role (defaults: user n0x, database zim)
createuser -s n0x
createdb -O n0x zim
#    Or edit [database] in config/config.yaml. Migrations apply automatically.

# 3. Build and run
cd src
zig build
./zig-out/bin/zim          # HTTP :10000, WebSocket :10001
# zig build run            # alternative

# 4. Test (integration tests skip cleanly when PostgreSQL is unreachable)
zig build test
```

Docker is an alternative:

```bash
cp .env.example .env       # fill in database/JWT/admin secrets
docker compose up -d --build
curl -fsS http://localhost:10000/ready
# optional admin console: docker compose --profile admin up -d
```

Point an OpenIM client at `http://localhost:10000` and `ws://localhost:10001`:

```dart
Zim.iMManager.initSDK(
  apiAddr: 'http://localhost:10000',
  wsAddr:  'ws://localhost:10001',
  platformID: 1, // iOS=1, Android=2, Web=5
  // ...
);
```

The bundled [`ui/zimapp`](ui/zimapp) Flutter client includes
[`zim_sdk`](ui/zimapp/zim_sdk), a pure-Dart SDK for this backend. Its
`backend_integration_test.dart` is the CI E2E suite.

### Client app identity

`ui/zimapp` ships under the **ZIM** product identity:

| Surface | Value |
|---------|-------|
| Display name (Android / iOS / macOS / web) | `ZIM` |
| Android `applicationId` + `namespace` | `com.zim.im` |
| iOS / macOS bundle identifier | `com.zim.im` |
| iOS app group | `group.com.zim.im` |
| URL scheme (deep links, QR codes) | `zim://` |
| GitHub OAuth callback scheme | `io.github.login` |
| Google OAuth fallback scheme | `zim.oauth` (real builds inject the reverse client id) |

Dart packages share the ZIM prefix (`zim_sdk`, `zim_common`, `zim_organization`,
`zim_working_circle`) and the SDK facade is `Zim` / `Zim.iMManager`. The full
before→after map and the list of intentional remaining upstream references live
in [docs/branding.md](docs/branding.md).

> **Migration note:** the previous demo identity was `io.openim.flutter.enterprise`
> (Android) / `io.openim.flutter.openim` (macOS). Because the application id and
> bundle identifier changed, **an existing OpenIM-signed install and the ZIM
> build are two separate apps**: ZIM installs alongside the old one and starts
> with empty local storage, so users must sign in again. Uninstall the old app
> after migrating. Push tokens must be re-registered under the new package/bundle
> id (Firebase / APNs), and the iOS app group changed from
> `group.cn.rentsoft.openim.flutter.rtc` to `group.com.zim.im` — re-provision the
> Push Notification Service extension with the new group before shipping.
> Friend/group QR links also changed (`io.openim.app/addFriend/…` →
> `zim://addFriend/…`); codes printed by the old build are not recognised.

### Configuration

Runtime configuration lives in [`config/config.yaml`](config/config.yaml).
Sections cover database, gateway ports, JWT, admin, metrics, object storage,
push, webhooks, RTC, queue and logging. Notable rules:

- `${VAR}` requires an environment variable (missing → startup fails);
  `${?VAR}` is optional.
- `ZIM_CONFIG=/path/to/config.yaml` selects another file.
- `[jwt] require_strong_secret: true` rejects shipped/weak secrets.
- Config is hot-reloaded when the file changes; ports and pool sizes need a
  restart.

### Deployment

See [docs/deployment.md](docs/deployment.md) for build, TLS, database sizing,
backup/restore, rolling upgrades, rollback and monitoring. Ready-made assets:

- [`Dockerfile`](Dockerfile) + [`docker-compose.yaml`](docker-compose.yaml)
- [`deploy/systemd/zim.service`](deploy/systemd/zim.service)
- [`deploy/nginx/zim.conf`](deploy/nginx/zim.conf) (TLS, HSTS, rate limits)
- [`deploy/k8s/zim.yaml`](deploy/k8s/zim.yaml) (2 replicas, PDB, probes)
- [`deploy/observability/`](deploy/observability) (Prometheus alerts, Grafana dashboard)
- [`scripts/backup.sh`](scripts/backup.sh), [`scripts/restore.sh`](scripts/restore.sh),
  [`docs/pitr.md`](docs/pitr.md)

## Compatibility

| Surface | Status |
|---------|--------|
| OpenIM HTTP API | `{errCode, errMsg, data}` envelope, camelCase DTOs, conversation IDs, seq/unread semantics; 238 route registrations |
| OpenIM WebSocket | `?v=<base64url JSON>` handshake (plus `sendID`/`userID` query fallbacks), JSON wrapper + protobuf, gzip/GOB, 1001–1007, 2001–2005, 2100 and 2101 |
| Official `openim-sdk-core` (Go) | Connect → login → send → push verified in local cross-validation |
| Bundled Zig SDK | `sdk_smoke`: gzip GOB handshake → 1001 → 1003 → 2001 push, run in CI |
| Flutter `zim_sdk` | Register/login/friend/message/sync/read flow against a live server, run in CI |
| OpenIM Flutter demo | `ui/zimapp` is based on the OpenIM Flutter demo; see [docs/flutter-feature-map.md](docs/flutter-feature-map.md) |

Not yet wire-complete: the full `open-im-chat` admin surface, RTC media
transport (zim provides meeting state, tokens and signalling; media is
delegated to LiveKit), and multi-region routing. See
[docs/ROADMAP.md](docs/ROADMAP.md).

## Performance

Measured with ReleaseFast builds on macOS workstations (Apple Silicon for the
short load test, Intel i9 for the 10-minute soak) against a local PostgreSQL.
These are capacity signals, not a 24-hour stability qualification.

| Workload | Throughput | Latency / notes |
|----------|-----------:|-----------------|
| 10-minute soak (20 users, 100 WS conns) | **1,161.9 msg/s** | 383,511 messages, **0 HTTP/WS errors**, p99 median 46.6 ms (worst 66.1 ms); WS 1,100/1,100 |
| HTTP load test (20 users, 20 threads, 10 s) | **1,082 msg/s** | 10,834 requests, **0 errors**, p50 17.3 / p95 29.4 / p99 39.4 ms |
| WS handshake + 1001 (150 conns @ 15/s) | **150/150** | p50 1.8 / p95 6.2 / p99 10.8 ms |
| In-process bench: login (PBKDF2) | ~75 ops/s | PBKDF2 is intentionally expensive |
| In-process bench: friend request | ~2,667 ops/s | 200 iterations |
| In-process bench: group create | ~2,740 ops/s | 200 iterations |
| In-process bench: message send | ~1,070 ops/s | transactional insert + conversation sync |

RSS during the 10-minute soak stayed at 20.4–23.4 MB after warmup with no
linear growth. The run also caught a real cross-replica fanout bug
(`pg_notify` was using a result check that never accepted `SELECT`), which was
fixed and is now covered by the two-instance cluster smoke. A 24-hour soak is
still required before claiming long-run stability; the procedure is in
[docs/soak.md](docs/soak.md). Full methodology and history:
[docs/benchmark.md](docs/benchmark.md).

## Testing and CI

| Gate | What it proves |
|------|----------------|
| `zig build test` | 104 backend tests: unit, contract (Testkit), PostgreSQL integration, transactions, migrations, RTC, admin, sync and protobuf round-trips |
| `zig fmt --check` | Formatting is stable |
| `zmodu audit` / `zmodu deadcode` | Module boundaries and no dead declarations |
| Smoke suite | Boot + `/health`, real WS handshake + 1001, gzip/GOB, Zig SDK send/receive, 1004 signal scoping, two-instance fanout |
| Flutter job | `dart analyze` zero errors, SDK/contract tests, real backend E2E |
| Docker job | Production image builds |
| `scripts/ci.sh` | Runs the full local gate (optional 60 s soak with `RUN_SOAK=1`) |

The GitHub Actions workflow runs the backend gate, the Docker build and the
Flutter E2E job on every push and pull request. See
[CONTRIBUTING.md](CONTRIBUTING.md) before opening a PR.

## Documentation

The complete index is [docs/README.md](docs/README.md). Popular entry points:

- [Architecture](docs/modulith-architecture.md) · [zent migration](docs/zent-migration.md)
- [Deployment](docs/deployment.md) · [PITR](docs/pitr.md) · [24h soak](docs/soak.md) · [multi-region](docs/multi-region.md)
- [Security audit](docs/security-audit.md) · [production readiness](docs/production-readiness.md) · [completeness](docs/completeness.md)
- [RTC signalling](docs/rtc-signalling.md) · [RTC client](docs/rtc-client.md) · [RTC media plan](docs/rtc-media-plan.md)
- [Flutter feature map](docs/flutter-feature-map.md) · [Flutter UI](docs/flutter-ui.md)
- [Changelog](CHANGELOG.md) · [Roadmap](docs/ROADMAP.md)

## Roadmap

zim is usable as a single-region IM backend today. The remaining work is
tracked in [docs/ROADMAP.md](docs/ROADMAP.md), including:

- 24-hour soak qualification and WAL-G/S3 restore drill
- LiveKit/RustFS/FCM/APNs credential-backed end-to-end validation
- external penetration test
- Flutter Android/iOS release builds and signing
- continued toolchain/dependency CVE tracking

## Contributing

Contributions are welcome. Start with [CONTRIBUTING.md](CONTRIBUTING.md) and
[CODE_OF_CONDUCT.md](CODE_OF_CONDUCT.md). In short: Zig-only backend, one
logical change per PR, parameterized SQL, explicit allocator ownership, and a
test for every behavior change. CI is the same gate you can run locally with
`bash scripts/ci.sh`.

## Security

Please report vulnerabilities privately via GitHub Security Advisories; do not
open a public issue. Supported versions, scope, response targets and
hardening defaults are in [SECURITY.md](SECURITY.md). The latest code and
configuration review is [docs/security-audit.md](docs/security-audit.md).

## License

[MIT](LICENSE). Third-party notices: [`ui/zimapp/NOTICE.md`](ui/zimapp/NOTICE.md)
and [`ui/admin/NOTICE.md`](ui/admin/NOTICE.md).
