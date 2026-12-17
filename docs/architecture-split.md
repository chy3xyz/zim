# Connection / Business Layer Split (goim-style) — Design & Progress

Status: **Phase 1 + Phase 2 + Phase 3 complete** (interface separation + bus dispatch + standalone comet binary; inline remains the default for single-process deployments).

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
| P2 | Client frames over the zmodu bus: `zim_req` / `zim_resp_{node}` topics + conn_id correlation. | **Done** |
| P3 | Standalone `zim-comet` binary reusing `ws_conn` (comet ↔ logic over bus). | **Done** |
| P4 | Horizontal validation: 50k+ WS connections across multiple comets. | Lite done (load+drain smoke); 50k soak remains |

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

## Phase 2 — client frames over the zmodu bus (complete)

Goal: decouple the *process* that terminates WS from the *process* that runs
business logic, without changing client-visible behavior.

### Implementation (`src/modules/ws_bus.zig`, new)

- Opt-in via `[gateway] ws_dispatch = "bus"` (default `"inline"`); requires
  `[cluster] fanout = "zmodu"` — without a registered bus transport it logs
  `ws_bus_unavailable` and stays inline (availability first). Any per-frame
  publish failure (bus down, envelope > 900 KB) also falls back inline.
- Topics on the same authenticated zmodu `DistributedEventBus` the fanout
  uses (`ws_fanout_zmodu` registers publish/subscribe/node-id into ws_bus —
  dependency-inverted, ws_bus imports no cluster implementation):
  - `zim_req` — comet → logic: `{o: origin, l: logic target, cid, uid, rid,
    mi: msgIncr, op: operationID, d: base64(protobuf), gob/gz/bg/pf: client
    flags}`.
  - `zim_resp_<origin>` — logic → comet: captured wire frames, captured
    peer frames (signals), state patches (background/logout).
- **Virtual client capture**: the logic worker builds a `WSClient` from the
  envelope flags with a `CaptureBuffer` attached; the existing
  reqIdentifier switch (root.zig, unchanged) runs against it and every
  `sendFrame` records post-gzip wire bytes. `sendToAuthenticatedPeers`
  records `PeerFrame`s into a thread-local capture instead of writing
  sockets. The comet replays frames verbatim (`sendRawFrame`), so
  GOB/gzip encoding is decided exactly once.
- **Routing**: `zim_req` is a broadcast — the envelope target `l` must match
  the receiving node's *identity* (not its configured `ws_logic_node`, which
  is where its comet sends; confusing the two makes a comet handle its own
  frames locally — caught by the cluster smoke log assertion).
  `[gateway] ws_logic_node` selects the target for this replica's comet
  (empty = self).
- **Workers**: the bus handler only parses + enqueues (publish dispatches
  local subscribers synchronously on the publisher thread, so business
  work must not run there). Requests shard by `conn_id` onto 4
  single-threaded workers, preserving per-connection order.
- **Correlation**: frames are addressed by `conn_id` (assigned in ws_conn
  at connect) + origin node in the resp topic; `msgIncr`/`operationID`
  echo through for client-side matching, unchanged.
- **State patches**: background-flag flips and logout (auth → false) made
  on the virtual client are applied to the real connection on resp
  delivery — logout last, after the echo frame (registry removal would
  hide the conn). `SubUserOnlineStatus` (2005) stays inline: it queries
  the comet's connection registry by definition.
- **Push path unchanged**: the logic node's `message_sent` handler pushes
  locally / publishes fanout exactly as before (verified end-to-end in
  the remote-logic smoke: B's logic emits, B's comet delivers to B).

### Known limitations (P3 concerns)

- Signal peer frames are replayed by the *origin* comet; a peer connected
  to a third comet does not receive 1004 (same as today's inline behavior
  — signals were always replica-local). Cross-comet signal delivery rides
  the `zim_push` fanout in P3.
- Bus-mode `handleWSSetBackgroundStatus`/logout patches cover the states
  the handlers actually mutate; `user_id` rebinding (legacy `Login`) is
  not bus-dispatched (legacy `reqFuncName` frames stay inline).
- At-most-once remains the contract: dropped requests reconcile via the
  SDK GetMaxSeq/pull resync.

### Verification

- Unit: ws_bus wire round-trip + virtual-client capture tests (114 total).
- `scripts/bus_smoke.sh`: single-instance loopback — sdk_smoke (GOB
  1001/1003/2001/NOTIFY), ws_smoke (text 1001), signal_smoke (1004
  scoping) all pass **through logic workers** (log-asserted
  `ws_bus_handled`, so a silent inline fallback fails the gate).
- `scripts/bus_cluster_smoke.sh`: two instances, A's comet →
  `ws_logic_node="zim-b"`; B's workers handle A's 1003, the 2001 push
  reaches B, and A's log proves zero local handling. Both scripts are
  CI gates now (`scripts/ci.sh` [7/7], workflow test job).

## Phase 3 — standalone comet binary (complete)

New build target `zim-comet` (`src/comet_main.zig`, ~6 MB vs zim's 19 MB —
Zig lazy compilation strips the business code it never references):

- **Init surface**: core + config + db_postgres + auth (token reads only)
  + ws_fanout_zmodu (bus) + ws_bus (comet role) + ws_conn. No gateway,
  message/group/friend services, crontask or push workers are started.
  Handshake tokens are opaque DB rows, so validation inherently reads
  `auth_tokens` — the comet's only DB access (route that through the bus
  later if a no-DB comet is ever required).
- **Roles**: `ws_bus` derives its role from config — `ws_logic_node`
  naming a peer makes the node a pure comet (no `zim_req` subscription,
  no logic workers); empty/self makes it a logic endpoint. The same
  binary code path serves embedded, hybrid and pure-comet nodes.
- **Frame handling**: the comet mirrors root's envelope parsing
  (text reqIdentifier JSON + binary GOB) and publishes via
  `ws_bus.publishRequest`. Legacy text `Login` stays connection-local;
  2005 online-status is answered from the local registry; legacy
  reqFuncName business frames are rejected explicitly (no silent drops).
- **Presence**: `ws_conn` gained a presence hook — when set (comet),
  online/offline transitions are published on `zim_presence` instead of
  direct `user.setOnline` writes, and the logic node applies them
  (`setOnline` + subscriber fan-out) exactly like the embedded path.
  Logout patches notify presence only when the hook is set (embedded
  behavior unchanged: root's logout handler owns that write).
- **Push**: message pushes reach comet-held sockets through the existing
  fanout topic (logic publishes, comet's fanout subscriber pushes
  locally) — verified by sdk_smoke's 2001/NOTIFY assertions against the
  comet port. Responses to the sender's own frames return over
  `zim_resp_<comet>`.
- **Config/deploy**: `deploy/config/comet.yaml` (bus + logic_node +
  shared secret; token-read DB section); the Docker image now also
  ships `/usr/local/bin/zim-comet` (same image, `--entrypoint` switch).
  Lifecycle is default-terminate (stateless process; clients resync).
- **Verification**: `scripts/comet_smoke.sh` (CI gate [8/8] + workflow
  parity) — logic `zim` (HTTP 10000, embedded WS parked unused) +
  standalone `zim-comet` on WS 10001: sdk_smoke/ws_smoke/signal_smoke all
  pass against the comet port; logs assert comet role + zero local
  handling, logic-side `ws_bus_handled`, and presence online/offline
  reports flowing comet → logic.

Deployable as 1 process (today's shape, comet embedded) or 2+ processes
(pure comets in front of logic nodes).

**P3 follow-ups — done (Phase 109):**

- **Cross-comet signal delivery**: captured peer frames are re-published
  on the `zim_signal` topic whenever the handling logic node differs from
  the origin comet; every other comet delivers to its local participants
  (origin skips its own copy — resp delivery already covered it). Loopback
  behavior is unchanged (no republish when origin == logic). Verified by
  `signal_cross_smoke.py` inside bus_cluster_smoke (member on instance B
  receives A's 1004; outsider on A suppressed; host echo intact).
- **Comet HTTP surface**: `zim-comet` serves `/health` + `/live`,
  `/ready` (bus transport active **and** token-read DB answers, real 503
  otherwise), and `/metrics` (`zim_ws_connections` gauge + fanout bus
  outbox series; `[metrics] token` Bearer when configured) on
  `[gateway] http_port` (skipped when 0 or equal to ws_port). Asserted by
  comet_smoke curls against the comet's probe port.

Open follow-up: P4 horizontal validation (many-comet load/drain).

## Phase 4 (lite validation complete; full-scale soak remains)

- `scripts/comet_load_smoke.sh` + `comet_load_smoke.py`: 1 logic + 2 pure
  comets, N users (CI: 24, local: 40) spread across comets — parallel
  handshakes (831–1,471/s on this Mac, Debug), a logic round-trip per
  connection, one cross-comet message, then comet1 is SIGTERM-drained
  while comet2 survivors and a reconnected refugee keep working. Log
  assertions pin the handled-frame count on the logic node. Numbers in
  `docs/benchmark.md`. The 50k+ multi-host soak still relies on the Linux
  ws-capacity evidence (zmodu #14) and remains a deployment-side exercise.

## Notes & constraints

- `ws_buffer_pool` stays `0` (per-connection alloc): zmodu `BufferPool.acquire`
  uses a cancelable mutex — `error.Canceled` under contention is treated as
  fatal by the WS read loop. File upstream issue before enabling.
- macOS caps concurrent WS dispatch at ~4,095 (process-init `std.Io.Threaded`);
  production path is Linux + `use_ws_uring` (10k/10k verified on OrbStack).
- The registry key / `client.user_id` are separate allocations (Phase 93 UAF
  fix) — preserved verbatim in `ws_conn.onConnect`.
