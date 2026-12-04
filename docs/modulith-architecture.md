# Modulith Architecture

zim runs the whole OpenIM server as **one Zig process** with strong module
boundaries. There is no service mesh, no message broker and no per-service
database. The design goal is operational simplicity without giving up the
domain separation that made the original microservices maintainable.

## Design principles

1. **One process, explicit modules.** Every domain is a zmodu module with a
   declared dependency list and a typed service interface. Cross-module calls go
   through the service, not another module's SQL.
2. **One database, owned tables.** PostgreSQL is the source of truth. Each
   module owns its persistence methods and tables; migrations are the DDL
   authority. zent schemas are query mappings, not a second migration system.
3. **Events for side effects.** Notifications, push, webhooks and conversation
   sync subscribe to events instead of extending the request path. The event
   bus is typed, supports synchronous and worker-pool (asynchronous) handlers,
   and every payload has an explicit owner.
4. **Dual-path persistence during migration.** Migrated methods prefer zent
   (`zent_db.getClient()` / `getDriver()`) and keep a legacy `db_postgres`
   branch as fallback. The fallback is removed only after the whole table/domain
   has moved and the compatibility tests stay green.
5. **Explicit memory ownership.** Request-scoped strings live in a per-request
   arena; state that outlives the request is duplicated into the global
   allocator. Async event payloads are copied and freed by the consumer.
6. **Fail closed at the edge.** Authentication, rate limits, CSP/security
   headers, strict config expansion and token validation run before business
   handlers.
7. **Horizontal scale without sticky sessions.** Multiple replicas share
   PostgreSQL; WebSocket fanout uses `LISTEN/NOTIFY`, and cron jobs use leases.

## Runtime topology

```
                       HTTP :10000                 WebSocket :10001
                           │                              │
                    ┌──────▼──────┐                ┌──────▼──────┐
                    │   gateway   │                │  websocket  │
                    │ middleware  │                │  protobuf   │
                    │ 238 routes  │                │  gzip/GOB   │
                    └──────┬──────┘                └──────┬──────┘
                           │                              │
        ┌──────────────────┼──────────────┐               │
        │                  │              │               │
  ┌─────▼─────┐     ┌──────▼─────┐  ┌─────▼──────┐  ┌─────▼──────┐
  │ auth/user │     │ friend/    │  │ office/    │  │ push/queue │
  │           │     │ group      │  │ organization│ │ third      │
  └─────┬─────┘     └──────┬─────┘  └─────┬──────┘  └─────┬──────┘
        │                  │              │               │
  ┌─────▼─────┐     ┌──────▼─────┐  ┌─────▼──────┐  ┌─────▼──────┐
  │ message   │     │conversation│  │ admin      │  │ ws_fanout  │
  └─────┬─────┘     └──────┬─────┘  └─────┬──────┘  └─────┬──────┘
        └──────────────────┴──────────────┴───────────────┘
                           │
                 ┌─────────▼─────────┐
                 │  db_postgres      │  legacy libpq pool, Tx
                 │  zent (ORM layer) │  typed client, TxClient
                 └─────────┬─────────┘
                           │
        ┌──────────────────┼───────────────────┐
        │                  │                   │
  ┌─────▼──────┐    ┌──────▼──────┐     ┌──────▼──────┐
  │ PostgreSQL │    │ PGMQ        │     │ S3/RustFS   │
  │ JSONB      │    │ (optional)  │     │ presign     │
  │ LISTEN/NOT │    │             │     │             │
  └────────────┘    └─────────────┘     └─────────────┘
```

`config`, `event_bus`, `crontask` and `zent_db`/`zent_schemas` cut across the
domains. They are infrastructure, not business modules:
`config` supplies typed settings, `event_bus` dispatches events, `crontask`
runs leases/cleanup/webhooks, and the zent layer provides typed persistence.

## Module responsibilities

| Module | Owns |
|--------|------|
| `config` | INI/YAML configuration, `${ENV}` expansion, hot reload, weak-secret predicates |
| `event_bus` | Typed event dispatch (sync + worker-pool async), subscriptions, payload ownership |
| `db_postgres` | libpq pool, transactions, parameterized query helpers, migration runner |
| `auth` | JWT issuance/validation, token store/cache, login policies, verification codes, password flows |
| `user` | Profiles, search, online status, account deletion cascade |
| `friend` | Friend requests, acceptance/decline, remarks, blacklist, incremental sync |
| `group` | Group CRUD, members, roles, join verification, mute, @all, ownership transfer, dismissal |
| `message` | Send/seq, edit/recall/delete, content types, options, notifications, filtering, BeforeSendMsg |
| `conversation` | Conversation rows, latest message, unread/read seq, incremental sync, sorted lists |
| `office` | Work moments, likes/comments, tags, collections, client config |
| `organization` | Departments, members, import, organization settings |
| `admin` | Admin login/seed, registration toggle, user blocks, app versions, defaults, notification accounts |
| `gateway` | HTTP server, 238 route registrations, auth/CORS/security middleware, request IDs, DTOs |
| `websocket` | OpenIM WS protocol, handshake auth, protobuf/gzip/GOB, kick/logout, online status, 1004 signals |
| `ws_fanout` | Cross-replica WebSocket delivery over PostgreSQL `LISTEN/NOTIFY` |
| `push` | Online WS push, offline PGMQ queue, DND, FCM/APNs vendor delivery |
| `queue` | PGMQ wrapper and graceful degradation when the extension is absent |
| `third` | S3/RustFS SigV4 presigning, device tokens, logs, webhook event queue |
| `crontask` | Cleanup, retention, webhook delivery, instance leases, config polling |

## Request lifecycle

1. **HTTP/WS accept** — zmodu's server reads the connection on a fiber; the
   router matches the path or the WS handshake.
2. **Middleware** — CORS/OPTIONS, security headers, auth (token → user),
   per-request arena, request ID. Public routes are an explicit whitelist.
3. **Handler** — native `http.Context` code binds JSON
   (`ctx.bindJson`), resolves the authenticated user, validates ownership and
   calls a module service.
4. **Service** — business validation (friendship, group membership, mute,
   blacklist, content filters, webhook callbacks) then persistence.
5. **Persistence** — one statement or a `TxClient` transaction. Conversation
   updates use `GREATEST` guards so seq/read seq never move backwards.
6. **Events** — state changes emit typed events. Synchronous subscribers run
   inline; asynchronous subscribers run on a worker pool. Notifications, push,
   webhook delivery and cross-replica fanout consume these events.
7. **Response** — a camelCase DTO in the OpenIM envelope
   (`{errCode, errMsg, data}`). Request-arena memory is released at the end of
   the request; explicitly global state is freed by its owner.

## Concurrency and backpressure

- zmodu runs a fiber-based HTTP server; blocking database work is bounded by
  connection pools rather than unbounded thread creation.
- Each module can declare `RuntimeOptions` (bulkhead, rate limiter, circuit
  breaker, worker pool). Gateway admission, database calls, WS and push have
  bulkheads; the DB layer records circuit-breaker outcomes.
- PostgreSQL pools: legacy libpq pool (default 20, hard cap 64) + zent pool
  (`max(max_conns/2, 8)`, capped at 16). Pool exhaustion returns 503 for auth
  instead of logging users out.
- Token validation is cached for 10 seconds; `forceLogout` invalidates the
  entry immediately.
- Cross-replica fanout publishes only for users without a local connection;
  receiving replicas re-read the message by `server_msg_id` and push to local
  sockets. Origin IDs prevent loops.
- Cron jobs acquire a `zim_leases` row; a crashed replica's lease expires and
  another replica takes over.

## Data and migrations

- DDL lives in `migrations/NNN_name.sql`, applied at startup in order and
  recorded in `schema_migrations`. A failed migration aborts startup.
- `zent_schemas.zig` maps tables used by typed queries. Undeclared columns
  (e.g. `TIMESTAMPTZ` audit fields) are never touched by zent.
- JSONB stores flexible payloads (`content`, `ex`, notification bodies) while
  indexed relational columns carry seq, ownership and timestamps.
- PGMQ is optional: when the extension is missing, queue operations degrade and
  the server still starts.
- See [zent-migration.md](zent-migration.md) for the persistence selection
  rules and [migrations/](../migrations) for the schema.

## Consistency and compatibility rules

- Message seq is allocated atomically per conversation; read seq and
  `group_at_type` are monotonic (`GREATEST`).
- System notifications use `n_<pair>` / `n_<groupID>` conversations and
  `isUnreadCount=false`, so they do not affect badges.
- Conversation IDs and DTO names follow OpenIM, not internal snake_case names.
- A wire change requires a contract test in `src/tests.zig` and an update to the
  compatibility table in the README.

## Further reading

- [Deployment](deployment.md) — process model, TLS, scaling, backups
- [zent migration](zent-migration.md) — dual-path persistence and transaction rules
- [Security audit](security-audit.md) — controls and known gaps
- [ROADMAP](ROADMAP.md) — multi-region, RTC media and remaining work
