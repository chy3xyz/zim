# Connection / Business Layer Split (goim-style) — Design & Progress

Status: **Phase 1 complete** (in-process interface separation, zero behavior change).

## Motivation

Today the WebSocket module is a monolith: `websocket/root.zig` owns the raw
transport (server lifecycle, handshake auth, per-IP rate limit, client
registry, frame codec, push delivery) **and** the business frame dispatch
(GetMaxSeq / SendMsg / PullMsg / Signal / Logout …). That coupling blocks:

- **P3**: running the connection layer as a standalone `zim-comet` binary
  (business logic lives in a separate `zim-logic` process).
- **P2**: sharding connections across comets while business handlers scale
  independently.

goim solved this by splitting the access layer (`comet`) from the logic layer
(`logic`) with a message queue in between. zim reproduces the same separation
incrementally, in four phases, each individually shippable and rollback-able.

## Phase plan

| Phase | Scope | State |
|-------|-------|-------|
| P1 | In-process interface separation: `ws_conn.zig` (connection layer) + handler seam in `websocket.zig`. Zero behavior change. | **Done** |
| P2 | Client frames over the zmodu bus: `zim_req` / `zim_resp_{node}` topics + msgIncr correlation. | Planned |
| P3 | Standalone `zim-comet` binary reusing `ws_conn` (comet ↔ logic over bus). | Planned |
| P4 | Horizontal validation: 50k+ WS connections across multiple comets. | Planned |

## Phase 1 — what changed

### New file: `src/modules/websocket/ws_conn.zig` (connection layer, ~970 lines)

Owns **everything transport** and imports **no business modules** (message /
friend / group / conversation / service / rtc_persistence are forbidden —
enforced by `zmodu audit`):

- WS server lifecycle (`startServer`, init/deinit, shutdown ordering).
- Handshake auth (`parseHandshake`: `?v=` base64url JSON form + legacy query
  form; token identity check against JWT claims) and per-IP handshake rate
  limit (`allowHandshake`).
- Client registry (`g_clients`: user → list of connections, login-policy
  kick, kick/online accounting, `hasLocalClient`).
- Frame codec: text (legacy JSON) vs binary (GOB) routing, gzip, ping/pong
  (`isTextPing`), bulkhead admission, 2100 server config.
- Push delivery: `pushToUser`, `pushToUsers`, `broadcast`,
  `pushMsgProtobuf`, `pushNotificationProtobuf`, `pushMsgProtobufToUsers`,
  `pushSignalToUsers`, `pushOnlineStatusChange`, `isUserBackground`,
  `markLoggedOut`, `sendToAuthenticatedPeers`, `kickUser`, `handleLogin`,
  `handleWSSubUserOnlineStatus`.

Business-adjacent calls it keeps (documented exceptions, audit-legal barrel
imports): `user_mod.setOnline` (online status flip on connect/disconnect) and
`auth_mod.parseToken` (handshake auth is a transport concern).

### `src/modules/websocket/root.zig` → business orchestrator (~260 lines)

- Keeps the business frame dispatch: `handleClientMessage` (legacy JSON),
  `handleClientMessageBinary` (GOB), `handleReqMessage` / `handleReqMessageDirect`
  (reqIdentifier switch → `service.zig` handlers), `handleWSSendSignalMsg`
  (uses `rtc_persistence` + `conn.sendToAuthenticatedPeers`),
  `handleWSLogout` (uses `conn.markLoggedOut`).
- Registers itself into the connection layer:
  `conn.setClientMessageHandler(&handleClientMessageDispatch)` in `init()`.
- Re-exports the full connection-layer API so **all existing callers are
  untouched**: `gateway/handlers/*`, `push/service.zig`, `ws_fanout.zig`,
  `ws_fanout_zmodu.zig`, `main.zig` event subscribers keep importing
  `websocket.zig` unchanged.
- `isTextPing` moved from `service.zig` to `ws_conn.zig` (frame-level concern).

### Interface contract

```
ws_conn.zig  (connection layer)
  imports:  zmodu, core, model, auth_mod, user_mod, config_mod  ← no business modules
  exposes:  init/deinit/startServer/setIo
            setClientMessageHandler(fn (*WSClient, payload, kind) void)
            push* / kickUser / hasLocalClient / markLoggedOut / handleLogin
            sendToAuthenticatedPeers / allowHandshake / isTextPing
            platformClass / shouldKickOld

websocket.zig (root, business orchestrator)
  imports:  ws_conn + service.zig + rtc_persistence (via handler) + gob
  exposes:  same public API as before (re-exports) — callers unchanged
```

Handler seam: the connection layer calls the registered handler **after**
handshake auth, ping/pong handling, gzip decompression and bulkhead
admission. `kind` is `.text` (legacy JSON envelope) or `.binary` (GOB).

### Zero-behavior-change verification

- `zig build test` — 110 tests green.
- `zmodu audit` 0 violations / `zmodu deadcode` 0 (business-import ban holds).
- `scripts/ci.sh` all gates green, including:
  - `sdk_smoke` (official-SDK-shape E2E: CONNECT/1001/1003/2001/NOTIFY),
  - `ws_smoke` (handshake + GetMaxSeq round-trip),
  - `signal_smoke` (1004 room-participant scoping),
  - two-instance cross-replica fanout (`cluster_smoke`).
- Line-for-line moves: `parseHandshake`, `onMessage` frame logic,
  push/broadcast bodies were moved verbatim.

## Phase 2 (planned) — client frames over the zmodu bus

Goal: decouple the *process* that terminates WS from the *process* that runs
business logic, without changing client-visible behavior.

- New topics on the zmodu event bus:
  - `zim_req` — comet → logic: `{node_id, conn_id, user_id, req_identifier,
    msg_incr, operation_id, payload}`.
  - `zim_resp_{node}` — logic → comet (per-node response topic; the logic
    node reads the reply target from the request envelope).
- Correlation: `msgIncr` already flows through the protocol; the comet keeps
  `conn_id → WSClient` and matches responses by request id + msgIncr.
- Push path: logic publishes `zim_push` with target user IDs; every comet
  filters for locally-held connections (today: in-process push +
  `ws_fanout` LISTEN/NOTIFY — same shape, one more hop).
- Rollout: env/config flag `[gateway] ws_dispatch = "inline" | "bus"`;
  inline stays the default until P3.

## Phase 3 (planned) — standalone comet binary

- New build target `zim-comet` linking `ws_conn.zig` + a thin bus adapter;
  `zim` (logic) keeps the business handlers and HTTP API.
- Comet owns: config (`[comet]` section: listen port, node id, bus peers),
  readiness endpoint, connection metrics.
- Logic owns: routes, DB, services, push fan-out over bus.
- Deployable as 1 process (today's shape, comet embedded) or 2+ processes.

## Phase 4 (planned) — horizontal validation

- 50k+ WS connections spread across N comets (Linux/OrbStack, `use_ws_uring`),
  verified handshake rate, fanout latency p99, graceful comet drain
  (kicked/logged-out connections re-route through the bus).
- Baseline reference: `docs/benchmark.md` WS section
  (1,253 handshakes/s, ~146 KB RSS per WS conn).

## Notes & constraints

- `ws_buffer_pool` stays `0` (per-connection alloc): zmodu `BufferPool.acquire`
  uses a cancelable mutex — `error.Canceled` under contention is treated as
  fatal by the WS read loop. File upstream issue before enabling.
- macOS caps concurrent WS dispatch at ~4,095 (process-init `std.Io.Threaded`);
  production path is Linux + `use_ws_uring` (10k/10k verified on OrbStack).
- The registry key / `client.user_id` are separate allocations (Phase 93 UAF
  fix) — preserved verbatim in `ws_conn.onConnect`.
