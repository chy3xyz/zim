//! Cross-replica WebSocket fanout over zmodu's `DistributedEventBus` — the
//! **opt-in** alternative to the PostgreSQL `LISTEN/NOTIFY` path in
//! `ws_fanout.zig` (Phase 94 evaluation prototype).
//!
//! Selected with `[cluster] fanout = "zmodu"`; the default stays `"postgres"`
//! and this file is then inert (never initialised, never started). The design
//! rationale, trade-offs and rollout plan are in
//! `docs/zmodu-cluster-evaluation.md`.
//!
//! Why this exists: the NOTIFY path is capped at 8 KB of payload, so it ships
//! only `(origin, conversation, server_msg_id, user ids)` and every receiving
//! replica re-reads the message row from PostgreSQL before it can push. The
//! zmodu bus frames up to 1 MiB (`NetworkTransport.MAX_MESSAGE_SIZE`), so the
//! body travels inline and a cross-replica push costs **one TCP write on the
//! sender and zero DB round-trips**.
//!
//! Wire format: one JSON document per event on topic `zim.ws.push`.
//!
//!     {"c":"si_a_b","s":"<serverMsgID>","n":false,"u":["b"],
//      "m":{"sendID":..,"recvID":..,"groupID":..,"clientMsgID":..,
//           "serverMsgID":..,"content":..,"seq":..,"sendTime":..,
//           "contentType":..,"sessionType":..}}
//!
//! Delivery semantics of the underlying bus (see DISTRIBUTED.md §2):
//!   * at-most-once by default — no WAL/DLQ is wired here, so a message that
//!     cannot be written to a peer is dropped after the bus's soft-backpressure
//!     quarantine (8 consecutive failures). Push is best-effort in the
//!     LISTEN/NOTIFY path too (NOTIFY is fire-and-forget), and clients recover
//!     via `GetMaxSeq` / `PullMsgBySeqList` on reconnect.
//!   * per-peer FIFO: the bus stamps a monotonic `seq` and serialises each
//!     peer's frames under that peer's write lock, so frames arrive in the
//!     order this node wrote them (cross-thread publish order is whatever order
//!     the writers take the lock; per-conversation ordering is recovered from
//!     the message `seq`, not from arrival order).
//!
//! Authentication: with `[cluster] secret` set (64 hex chars = 32 bytes), the
//! bus runs its challenge-response identity binding and per-frame HMAC-SHA256.
//! One cluster-wide secret is turned into **per-node** credentials
//! (`HMAC-SHA256(secret, "zim-bus:" ++ node_id)`) because the bus itself only
//! signs with `own_key` and verifies with `peer_keys[id]` — a shared secret
//! alone leaves the bus unable to complete a handshake. Without a secret and
//! with peers configured, `init` refuses (no bare-frame cluster); a single-node
//! probe stays on the bus's warning path. Cluster ports are meant for a trusted
//! L2 segment (no TLS: the framework is plaintext + HMAC by design, see
//! DISTRIBUTED.md §5).

const std = @import("std");
const core = @import("core");
const zmodu = @import("zmodu");
const config_mod = @import("config/api.zig");
const ws = @import("websocket/api.zig");
const sdkws = @import("sdkws");
const ws_bus = @import("websocket/transport/ws_bus.zig");

/// One topic for both message and notification pushes; `n` discriminates the
/// client-side envelope (`msgs` vs `notificationMsgs`), exactly like the
/// NOTIFY payload's `n` flag.
const topic = "zim.ws.push";

/// Frame budget. `NetworkTransport.MAX_MESSAGE_SIZE` is 1 MiB; a 2 000-ID
/// fan-out (~36 bytes/ID) plus a 64 KB message body stays around 140 KB, and
/// the bus drops (does not truncate) anything over 1 MiB.
const users_per_frame = 2000;

const Peer = struct {
    id: []const u8,
    address: std.Io.net.IpAddress,
};

var g_bus: ?zmodu.DistributedEventBus = null;
var g_running = std.atomic.Value(bool).init(false);
var g_thread: ?std.Thread = null;
var g_allocator: std.mem.Allocator = undefined;
/// True once `init` has touched `g_allocator` — the guard that makes
/// `deinit()` safe in the default (`postgres`) configuration, where this
/// module is never initialised at all.
var g_allocator_ready: bool = false;
var g_node_id: []u8 = &.{};
var g_peers: std.ArrayList(Peer) = .empty;
var g_reconnect_ms: u32 = 5000;
/// Last `droppedQueueFull()` reported by the supervisor; used to log growth
/// without scraping a metric on every publish.
var g_dropped_reported: u64 = 0;

/// Set once `init` succeeded. Reads happen on request threads (`publish`) and
/// on the bus's reader fiber; writes only in `init`/`deinit`.
var g_initialized: bool = false;

/// Phase 2 bus-dispatch topics (`zim_req` / `zim_resp_<node>`, owned by
/// ws_bus.zig): topic → ws_bus handler. The bus subscription itself is the
/// single `routeTopicEvent` callback registered per topic; this map routes
/// the event to the owning handler. Guarded by init-time-only writes and
/// read-only afterwards (bus fibers + publisher threads read concurrently).
var g_topic_handlers: std.StringHashMap(ws_bus.EventHandler) = undefined;
var g_topic_handlers_init: bool = false;

/// The JSON document an event carries. Short keys keep a fan-out frame small;
/// `m` is absent when the caller had no body to hand (then the receiver falls
/// back to a `server_msg_id` lookup, same as the NOTIFY path).
const WireBody = struct {
    sendID: []const u8 = "",
    recvID: []const u8 = "",
    groupID: []const u8 = "",
    clientMsgID: []const u8 = "",
    serverMsgID: []const u8 = "",
    content: []const u8 = "",
    seq: i64 = 0,
    sendTime: i64 = 0,
    contentType: i32 = 0,
    sessionType: i32 = 0,
};

const Wire = struct {
    /// conversation id
    c: []const u8 = "",
    /// server message id (fallback lookup key, also the dedup key)
    s: []const u8 = "",
    /// notification envelope (`notificationMsgs`) instead of `msgs`
    n: bool = false,
    /// receivers this replica does not hold a local socket for
    u: []const []const u8 = &.{},
    /// inline message body (zmodu path only — exceeds the 8 KB NOTIFY cap)
    m: ?WireBody = null,
    /// "kick" for the admin ban broadcast
    k: []const u8 = "",
};

pub fn isActive() bool {
    return g_initialized and g_running.load(.acquire);
}

/// Prometheus text for the bus outbox: the aggregate drop counter plus the
/// per-peer depth/age/drop snapshot (zmodu v0.43.14 #15). Empty when the
/// adapter is not active. Caller owns the returned slice.
pub fn prometheusText(allocator: std.mem.Allocator) ![]u8 {
    if (!isActive()) return allocator.dupe(u8, "");
    const bus = if (g_bus) |*b| b else return allocator.dupe(u8, "");

    var aw: std.Io.Writer.Allocating = .init(allocator);
    errdefer aw.deinit();
    try aw.writer.print(
        "# HELP zim_ws_fanout_dropped_queue_full_total Bus frames dropped or evicted on a full peer outbox\n" ++
            "# TYPE zim_ws_fanout_dropped_queue_full_total counter\n" ++
            "zim_ws_fanout_dropped_queue_full_total {d}\n" ++
            "# HELP zim_ws_fanout_peer_queue_depth Per-peer outbox depth\n" ++
            "# TYPE zim_ws_fanout_peer_queue_depth gauge\n",
        .{bus.droppedQueueFull()},
    );

    const snaps = bus.snapshotPeerOutboxes(allocator) catch return aw.toOwnedSlice();
    defer {
        for (snaps) |s| allocator.free(s.peer_id);
        allocator.free(snaps);
    }
    for (snaps) |s| {
        // Peer ids are operator-provided; keep the label syntactically safe and
        // skip anything that would need escaping rather than emit broken text.
        if (!safeLabel(s.peer_id)) continue;
        try aw.writer.print("zim_ws_fanout_peer_queue_depth{{peer=\"{s}\"}} {d}\n", .{ s.peer_id, s.depth });
        try aw.writer.print("zim_ws_fanout_peer_oldest_queued_ms{{peer=\"{s}\"}} {d}\n", .{ s.peer_id, s.oldest_queued_ms });
        try aw.writer.print("zim_ws_fanout_peer_dropped_queue_full_total{{peer=\"{s}\"}} {d}\n", .{ s.peer_id, s.dropped_queue_full });
    }
    return aw.toOwnedSlice();
}

fn safeLabel(s: []const u8) bool {
    if (s.len == 0 or s.len > 64) return false;
    for (s) |ch| switch (ch) {
        'a'...'z', 'A'...'Z', '0'...'9', '_', '-', '.' => {},
        else => return false,
    };
    return true;
}

/// Bring the bus up. Returns an error on any failure so the caller
/// (`ws_fanout.init`) can fall back to the PostgreSQL path instead of running
/// with no cross-replica delivery at all.
pub fn init(allocator: std.mem.Allocator, cfg: config_mod.Config) !void {
    if (g_initialized) return;
    g_allocator = allocator;
    g_allocator_ready = true;
    // Any failure below unwinds through `teardown`, which tolerates partial
    // state (empty peer list, null bus) so the caller can fall back to the
    // PostgreSQL transport with nothing left allocated.
    errdefer teardown();

    // Identity: [cluster] node_id → [gateway] instance_id → generated. The
    // bus keys peers by id, so a stable value across restarts matters.
    if (cfg.cluster.node_id.len > 0) {
        g_node_id = try allocator.dupe(u8, cfg.cluster.node_id);
    } else if (cfg.gateway.instance_id.len > 0) {
        g_node_id = try allocator.dupe(u8, cfg.gateway.instance_id);
    } else {
        var bytes: [8]u8 = undefined;
        core.secureRandomBytes(&bytes);
        const hex = std.fmt.bytesToHex(bytes, .lower);
        g_node_id = try std.fmt.allocPrint(allocator, "zim-{s}", .{hex});
    }

    try parsePeers(allocator, core.getIo(), cfg.cluster.peers);

    g_bus = try zmodu.DistributedEventBus.init(allocator, core.getIo(), g_node_id);

    if (parseSecret(cfg.cluster.secret)) |master| {
        // zmodu v0.43.12 derives per-node keys from `cluster_secret` itself
        // (issue #5 fixed upstream), but this adapter keeps its own
        // domain-separated derivation and sends explicit A-1 keys (explicit
        // keys disable the upstream fallback) so the key layout stays stable
        // across zmodu versions:
        //
        //     key(node) = HMAC-SHA256(master, "zim-bus:" ++ node)
        //
        // so this node signs with its own key and verifies each peer with the
        // key that peer derives for itself — a holder of one derived key can no
        // longer appear as another node, which is what the shared frame MAC
        // alone could not stop.
        const own = deriveKey(master, g_node_id);
        if (g_bus) |*bus| {
            bus.setClusterSecret(master);
            bus.setOwnKey(own);
            for (g_peers.items) |peer| {
                bus.setPeerKey(peer.id, deriveKey(master, peer.id)) catch |err| {
                    core.logJson(.{
                        .event = "ws_fanout_peer_key_failed",
                        .module = "ws_fanout",
                        .level = "error",
                        .peer = peer.id,
                        .err = @errorName(err),
                    });
                    return err;
                };
            }
        }
    } else if (cfg.cluster.secret.len > 0) {
        // A malformed secret must not silently downgrade to bare frames.
        core.logJson(.{
            .event = "ws_fanout_cluster_secret_invalid",
            .module = "ws_fanout",
            .level = "error",
            .detail = "expected 64 hex chars (32 bytes)",
        });
        return error.InvalidClusterSecret;
    } else if (g_peers.items.len > 0) {
        // Multi-node with no credential: the bus would run the bare-frame path
        // (any host that reaches the port can publish). Refuse rather than ship
        // that silently; a single-node probe with no peers stays allowed.
        core.logJson(.{
            .event = "ws_fanout_cluster_secret_missing",
            .module = "ws_fanout",
            .level = "error",
            .detail = "multi-node zmodu fanout requires [cluster] secret",
        });
        return error.ClusterSecretRequired;
    }

    try g_bus.?.subscribe(topic, onEvent);
    // Phase 2 (docs/architecture-split.md): hand the live bus to ws_bus so
    // client frames can travel `zim_req`/`zim_resp_<node>` over the same
    // authenticated connection this fanout already maintains. ws_bus reads
    // the registration at its own init (after app.start) and stays inline
    // when it never happens (postgres fanout mode).
    ws_bus.registerTransport(&publishTopicAdapter, &subscribeTopicAdapter, &nodeIdAdapter, &peerKnownAdapter);
    // v0.43.13 #7 Phase A snapshots peers and writes outside `nodes_lock`, so a
    // slow peer no longer blocks the registry; each socket write is still
    // bounded by `outbound_send_timeout_ms`.
    if (cfg.cluster.send_timeout_ms > 0) {
        if (g_bus) |*bus| bus.outbound_send_timeout_ms = cfg.cluster.send_timeout_ms;
    }
    // #11 / 1.1-B: publish enqueues into a per-peer bounded outbox (one shared
    // drain fiber preserves peer FIFO/seq). `drop_oldest` keeps the newest
    // signals under burst; a dropped push is reconciled by the client's
    // GetMaxSeq / pull path (at-most-once contract, DISTRIBUTED.md §2.1).
    if (g_bus) |*bus| {
        bus.setOutboundConfig(.{
            .queue_capacity = 1024,
            .overflow = .drop_oldest,
            .drain_batch = 64,
        }) catch |err| {
            core.logJson(.{
                .event = "ws_fanout_outbound_config_failed",
                .module = "ws_fanout",
                .level = "error",
                .err = @errorName(err),
            });
            return err;
        };
    }
    try g_bus.?.start(cfg.cluster.port);

    g_reconnect_ms = if (cfg.cluster.reconnect_ms == 0) 5000 else cfg.cluster.reconnect_ms;

    g_initialized = true;
    g_running.store(true, .release);
    // Dials happen on the supervisor, not here: `connectToNode` is a blocking
    // dial (up to the bus's 5 s connect timeout per peer), and an unreachable
    // peer must not delay module startup. The first sweep runs immediately.
    g_thread = std.Thread.spawn(.{}, supervisor, .{}) catch |err| {
        // The bus is up and can still receive; without the supervisor only the
        // outbound dials are missing (they are re-tried by nothing else).
        core.logJson(.{
            .event = "ws_fanout_supervisor_spawn_failed",
            .module = "ws_fanout",
            .level = "warn",
            .err = @errorName(err),
        });
        return;
    };

    core.logJson(.{
        .event = "ws_fanout_ready",
        .transport = "zmodu",
        .node = g_node_id,
        .port = cfg.cluster.port,
        .peers = g_peers.items.len,
        .auth = cfg.cluster.secret.len > 0,
    });
}

pub fn deinit() void {
    if (!g_allocator_ready) return;
    teardown();
}

/// Unwind — from a failed `init` or from `deinit`. Every field is tolerated in
/// its "never acquired" shape, so it is safe on a partially-built adapter.
fn teardown() void {
    g_initialized = false;
    g_running.store(false, .release);
    g_dropped_reported = 0;
    if (g_topic_handlers_init) {
        var hit = g_topic_handlers.iterator();
        while (hit.next()) |entry| g_allocator.free(entry.key_ptr.*);
        g_topic_handlers.deinit();
        g_topic_handlers_init = false;
    }
    if (g_thread) |t| {
        t.join();
        g_thread = null;
    }
    // Disconnect every peer BEFORE bus.deinit: closing the outboxes lets
    // drain fibers finish their current batch and exit, instead of
    // `stop()` awaiting a drain that keeps writing to a peer nobody tore
    // down. (Observed once in the P4 load smoke: stop() awaited >15 min
    // with a drain fiber parked in sendFramedBatch's writeFull despite
    // SO_SNDTIMEO being configured — filed upstream; this is the cheap
    // local mitigation, not a substitute for the bounded-write fix.)
    if (g_bus) |*bus| {
        if (bus.snapshotNodes(g_allocator)) |snap| {
            var snapshot = snap;
            defer snapshot.deinit();
            for (g_peers.items) |peer| bus.disconnectNode(peer.id);
        } else |_| {}
    }
    if (g_bus) |*bus| bus.deinit();
    g_bus = null;
    deinitPeers();
    if (g_node_id.len > 0) g_allocator.free(g_node_id);
    g_node_id = &.{};
    g_allocator_ready = false;
}

fn deinitPeers() void {
    for (g_peers.items) |peer| g_allocator.free(peer.id);
    g_peers.deinit(g_allocator);
    g_peers = .empty;
}

/// `"id@host:port,id2@host2:port2"` → peers. Entries without `@id` are
/// rejected: the bus keys its registry and its keys by node id, so a
/// host-keyed entry could never be authenticated or routed.
fn parsePeers(allocator: std.mem.Allocator, io: std.Io, spec: []const u8) !void {
    var it = std.mem.splitScalar(u8, spec, ',');
    while (it.next()) |raw| {
        const entry = std.mem.trim(u8, raw, " \t\r\n");
        if (entry.len == 0) continue;
        const at = std.mem.indexOfScalar(u8, entry, '@') orelse {
            core.logJson(.{
                .event = "ws_fanout_peer_invalid",
                .module = "ws_fanout",
                .level = "warn",
                .peer = entry,
                .detail = "expected <id>@<host>:<port>",
            });
            continue;
        };
        const id = std.mem.trim(u8, entry[0..at], " \t");
        const host_port = std.mem.trim(u8, entry[at + 1 ..], " \t");
        const colon = std.mem.lastIndexOfScalar(u8, host_port, ':') orelse continue;
        const host = host_port[0..colon];
        const port = std.fmt.parseInt(u16, host_port[colon + 1 ..], 10) catch continue;
        if (id.len == 0 or host.len == 0) continue;
        // zmodu #8: literals, `localhost` and DNS names (Compose/K8s service
        // names). The address is resolved once here; a peer that changes IP
        // needs a process restart until upstream adds re-resolve-on-failure.
        const address = zmodu.netdial.resolveHost(io, host, port) catch |err| {
            core.logJson(.{
                .event = "ws_fanout_peer_unresolved",
                .module = "ws_fanout",
                .level = "warn",
                .peer = entry,
                .err = @errorName(err),
            });
            continue;
        };
        const id_copy = try allocator.dupe(u8, id);
        errdefer allocator.free(id_copy);
        try g_peers.append(allocator, .{ .id = id_copy, .address = address });
    }
}

fn parseSecret(spec: []const u8) ?[32]u8 {
    const trimmed = std.mem.trim(u8, spec, " \t\r\n\"'");
    if (trimmed.len != 64) return null;
    var out: [32]u8 = undefined;
    _ = std.fmt.hexToBytes(&out, trimmed) catch return null;
    return out;
}

/// Per-node credential derived from the cluster-wide master secret:
/// `HMAC-SHA256(master, "zim-bus:" ++ node_id)`. Both sides compute the same
/// value for a given id, so `peer_keys[id]` equals that node's `own_key`.
fn deriveKey(master: [32]u8, node_id: []const u8) [32]u8 {
    var mac = std.crypto.auth.hmac.sha2.HmacSha256.init(&master);
    mac.update("zim-bus:");
    mac.update(node_id);
    var out: [32]u8 = undefined;
    mac.final(&out);
    return out;
}

/// Reconnect sweep. The bus does not re-dial on its own: a peer whose socket
/// dropped stays registered with `socket == null` (`_ = sendToNode` reports
/// NotConnected), and `connectToNode` returns early for a registered id — so
/// recovery is `disconnectNode` (drop the dead entry) then `connectToNode`.
fn supervisor() void {
    const allocator = g_allocator;
    while (g_running.load(.acquire)) {
        const bus = if (g_bus) |*b| b else break;

        // Sweep first, then sleep: the first pass is the initial dial, so a
        // replica starts publishing as soon as the peers answer, without
        // making module startup wait on an unreachable peer.
        if (bus.snapshotNodes(allocator)) |snap| {
            // `|snap|` binds by value; this is the only owner of the copy, so
            // exactly one deinit runs (the temporary is never deinited).
            var snapshot = snap;
            defer snapshot.deinit();
            for (g_peers.items) |peer| {
                var connected = false;
                for (snapshot.peers) |live| {
                    if (std.mem.eql(u8, live.id, peer.id) and live.connected) {
                        connected = true;
                        break;
                    }
                }
                if (connected) continue;
                // `connectToNode` returns early for an id already registered,
                // so a dead entry has to be dropped before a redial.
                bus.disconnectNode(peer.id);
                bus.connectToNode(peer.id, peer.address) catch {};
            }
        } else |_| {}

        // #11-C: the bus exposes the drop counter without a metrics sink; log
        // growth from the supervisor so an operator sees queue overflow even
        // when `/metrics` is not scraped.
        const dropped = bus.droppedQueueFull();
        if (dropped != g_dropped_reported) {
            core.logJson(.{
                .event = "ws_fanout_dropped_queue_full",
                .module = "ws_fanout",
                .level = "warn",
                .dropped = dropped,
                .delta = dropped -| g_dropped_reported,
                .queue_capacity = 1024,
            });
            g_dropped_reported = dropped;
        }

        std.Io.sleep(core.getIo(), .{ .nanoseconds = @as(u64, g_reconnect_ms) * 1_000_000 }, .real) catch break;
    }
}

// ── ws_bus transport registration (Phase 2 dispatch) ─────────────────────

fn publishTopicAdapter(topic_name: []const u8, payload: []const u8) !void {
    if (!isActive()) return error.BusInactive;
    if (g_bus) |*bus| try bus.publish(topic_name, payload);
}

fn subscribeTopicAdapter(topic_name: []const u8, handler: ws_bus.EventHandler) !void {
    if (!g_topic_handlers_init) {
        g_topic_handlers = std.StringHashMap(ws_bus.EventHandler).init(g_allocator);
        g_topic_handlers_init = true;
    }
    // One bus subscription per topic: `routeTopicEvent` is appended once
    // and dispatch is table-driven, so a repeat subscribe must not stack
    // a second callback (which would double-deliver every event).
    if (g_topic_handlers.contains(topic_name)) return;
    if (g_bus) |*bus| try bus.subscribe(topic_name, &routeTopicEvent);
    const key = try g_allocator.dupe(u8, topic_name);
    errdefer g_allocator.free(key);
    try g_topic_handlers.put(key, handler);
}

fn routeTopicEvent(event: zmodu.DistributedEventBus.NetworkEvent) void {
    if (!g_topic_handlers_init) return;
    if (g_topic_handlers.get(event.topic)) |handler| {
        handler(event.topic, event.source_node, event.payload);
    }
}

fn nodeIdAdapter() []const u8 {
    return g_node_id;
}

/// True when the bus registry holds an entry (with outbox) for this peer —
/// including a reservation whose dial is still in flight, since publishes
/// then queue and drain on connect. False when the peer is unknown to the
/// bus and a publish would fan out to nobody (ws_bus consults this to
/// fail fast instead of silently dropping into the void).
fn peerKnownAdapter(peer_id: []const u8) bool {
    if (!isActive()) return false;
    const bus = if (g_bus) |*b| b else return false;
    const snaps = bus.snapshotPeerOutboxes(g_allocator) catch return false;
    defer {
        for (snaps) |s| g_allocator.free(s.peer_id);
        g_allocator.free(snaps);
    }
    for (snaps) |s| {
        if (std.mem.eql(u8, s.peer_id, peer_id)) return true;
    }
    return false;
}

/// This node's cluster-bus id (empty until init). Used by the standalone
/// comet binary for its startup banner.
pub fn nodeId() []const u8 {
    return g_node_id;
}

// ── publishing ─────────────────────────────────────────────────────────────

pub fn publishMessage(
    conversation_id: []const u8,
    server_msg_id: []const u8,
    user_ids: []const []const u8,
    msg: ?sdkws.MsgData,
) void {
    publishKind(conversation_id, server_msg_id, user_ids, msg, false);
}

pub fn publishNotification(
    conversation_id: []const u8,
    server_msg_id: []const u8,
    user_ids: []const []const u8,
    msg: ?sdkws.MsgData,
) void {
    publishKind(conversation_id, server_msg_id, user_ids, msg, true);
}

fn publishKind(
    conversation_id: []const u8,
    server_msg_id: []const u8,
    user_ids: []const []const u8,
    msg: ?sdkws.MsgData,
    notification: bool,
) void {
    if (!isActive() or user_ids.len == 0) return;
    const allocator = core.getAllocator();

    const body: ?WireBody = if (msg) |m| .{
        .sendID = m.send_id,
        .recvID = m.recv_id,
        .groupID = m.group_id,
        .clientMsgID = m.client_msg_id,
        .serverMsgID = m.server_msg_id,
        .content = m.content,
        .seq = m.seq,
        .sendTime = m.send_time,
        .contentType = m.content_type,
        .sessionType = m.session_type,
    } else null;

    var start: usize = 0;
    while (start < user_ids.len) : (start += users_per_frame) {
        const end = @min(start + users_per_frame, user_ids.len);
        publishChunk(allocator, .{
            .c = conversation_id,
            .s = server_msg_id,
            .n = notification,
            .u = user_ids[start..end],
            .m = body,
        });
    }
}

/// Serialise one chunk and hand it to the bus. `publish` serialises
/// synchronously, so the buffer does not outlive this call. The local topic
/// callback is skipped by `onEvent` (source == self) because the caller has
/// already pushed to its own sockets.
fn publishChunk(allocator: std.mem.Allocator, payload: Wire) void {
    const json = std.json.Stringify.valueAlloc(allocator, payload, .{}) catch |err| {
        core.logJson(.{
            .event = "ws_fanout_publish_failed",
            .module = "ws_fanout",
            .transport = "zmodu",
            .level = "warn",
            .err = @errorName(err),
        });
        return;
    };
    defer allocator.free(json);
    if (g_bus) |*bus| {
        bus.publish(topic, json) catch |err| {
            core.logJson(.{
                .event = "ws_fanout_publish_failed",
                .module = "ws_fanout",
                .transport = "zmodu",
                .level = "warn",
                .err = @errorName(err),
            });
        };
    }
}

pub fn publishKick(user_ids: []const []const u8) void {
    if (!isActive() or user_ids.len == 0) return;
    const allocator = core.getAllocator();
    var start: usize = 0;
    while (start < user_ids.len) : (start += users_per_frame) {
        const end = @min(start + users_per_frame, user_ids.len);
        publishChunk(allocator, .{ .k = "kick", .u = user_ids[start..end] });
    }
}

// ── delivering ─────────────────────────────────────────────────────────────

/// Inbound event handler — runs on the bus's per-connection read fiber.
/// Everything it touches (`push`, `hasLocalClient`) is bounded and in-memory;
/// the payload slices are borrowed from the bus's arena and are only valid for
/// this call.
fn onEvent(event: zmodu.DistributedEventBus.NetworkEvent) void {
    // `publish` also dispatches the event to local subscribers; the publishing
    // replica already pushed to its own sockets before publishing, so its own
    // events must be ignored here.
    if (std.mem.eql(u8, event.source_node, g_node_id)) return;
    if (!std.mem.eql(u8, event.topic, topic)) return;

    var arena = std.heap.ArenaAllocator.init(core.getAllocator());
    defer arena.deinit();
    const allocator = arena.allocator();

    const parsed = std.json.parseFromSlice(Wire, allocator, event.payload, .{
        .ignore_unknown_fields = true,
    }) catch return;
    defer parsed.deinit();
    const note = parsed.value;

    if (std.mem.eql(u8, note.k, "kick")) {
        for (note.u) |user| ws.kickUser(user, "kicked by administrator");
        return;
    }
    if (note.u.len == 0) return;

    const msg: ?sdkws.MsgData = if (note.m) |m| .{
        .send_id = m.sendID,
        .recv_id = m.recvID,
        .group_id = m.groupID,
        .client_msg_id = m.clientMsgID,
        .server_msg_id = m.serverMsgID,
        .content = m.content,
        .seq = m.seq,
        .send_time = m.sendTime,
        .content_type = m.contentType,
        .session_type = m.sessionType,
    } else null;

    // No inline body: fall back to the NOTIFY path's `server_msg_id` lookup.
    // Kept so a publisher without a body (e.g. an older replica during a
    // rolling upgrade) still delivers instead of silently dropping. The lookup
    // allocates from the callback arena, which is released below.
    var looked_up: ?sdkws.MsgData = null;
    if (msg == null) {
        if (note.s.len == 0) return;
        looked_up = lookupMessage(allocator, note.s) orelse return;
    }
    const data = msg orelse looked_up.?;

    for (note.u) |user| {
        if (!ws.hasLocalClient(user)) continue;
        if (note.n) {
            ws.pushNotificationProtobuf(user, note.c, data);
        } else {
            ws.pushMsgProtobuf(user, note.c, data);
        }
    }
}

/// `server_msg_id` fallback: identical row → `MsgData` mapping as the
/// PostgreSQL path (`ws_fanout.handleNotification`). Strings are allocated from
/// `allocator` (the callback arena), so the caller releases nothing.
fn lookupMessage(allocator: std.mem.Allocator, server_msg_id: []const u8) ?sdkws.MsgData {
    const db_mod = @import("db_postgres/service.zig");
    const result = db_mod.getClient().queryParams(
        "SELECT sender_id, receiver_id, group_id, client_msg_id, server_msg_id, content, seq, send_time, content_type, session_type " ++
            "FROM messages WHERE server_msg_id = $1 LIMIT 1",
        &.{.{ .string = server_msg_id }},
    ) catch return null;
    defer freeRows(result);
    if (result.rows.len == 0) return null;
    const row = result.rows[0];
    if (row.len < 10) return null;
    return .{
        .send_id = allocator.dupe(u8, row[0]) catch return null,
        .recv_id = allocator.dupe(u8, row[1]) catch return null,
        .group_id = allocator.dupe(u8, row[2]) catch return null,
        .client_msg_id = allocator.dupe(u8, row[3]) catch return null,
        .server_msg_id = allocator.dupe(u8, row[4]) catch return null,
        .content = allocator.dupe(u8, row[5]) catch return null,
        .seq = std.fmt.parseInt(i64, row[6], 10) catch 0,
        .send_time = std.fmt.parseInt(i64, row[7], 10) catch 0,
        .content_type = std.fmt.parseInt(i32, row[8], 10) catch 0,
        .session_type = std.fmt.parseInt(i32, row[9], 10) catch 0,
    };
}

fn freeRows(result: @import("db_postgres/service.zig").QueryResult) void {
    const allocator = core.getAllocator();
    for (result.rows) |row| {
        for (row) |cell| allocator.free(cell);
        allocator.free(row);
    }
    allocator.free(result.rows);
}

// ── tests (no sockets: parsing and the wire shape only) ────────────────────

test "fanout adapter parses peers and rejects id-less entries" {
    const allocator = std.testing.allocator;
    const saved_allocator = g_allocator;
    const saved_peers = g_peers;
    defer {
        for (g_peers.items) |p| allocator.free(p.id);
        g_peers.deinit(allocator);
        g_allocator = saved_allocator;
        g_peers = saved_peers;
    }
    g_allocator = allocator;
    g_peers = .empty;

    try parsePeers(allocator, std.testing.io, " zim-a@127.0.0.1:17000 , broken , zim-b@10.0.0.2:17001, zim-c@localhost:17002,");
    try std.testing.expectEqual(@as(usize, 3), g_peers.items.len);
    try std.testing.expectEqualStrings("zim-a", g_peers.items[0].id);
    try std.testing.expectEqual(@as(u16, 17001), g_peers.items[1].address.getPort());
    // zmodu #8: `localhost` (and DNS names) resolve through netdial, not just
    // IP literals.
    try std.testing.expectEqualStrings("zim-c", g_peers.items[2].id);
    try std.testing.expectEqual(@as(u16, 17002), g_peers.items[2].address.getPort());
}

test "fanout adapter requires a 32-byte hex secret" {
    const hex = "00112233445566778899aabbccddeeff00112233445566778899aabbccddeeff";
    const key = parseSecret(hex) orelse return error.TestUnexpectedResult;
    try std.testing.expectEqual(@as(u8, 0x00), key[0]);
    try std.testing.expectEqual(@as(u8, 0xff), key[31]);

    // Empty, short, non-hex and 66-char inputs are all "no key", never a
    // silent downgrade (init turns a non-empty unparsable value into an error).
    try std.testing.expect(parseSecret("") == null);
    try std.testing.expect(parseSecret("00") == null);
    try std.testing.expect(parseSecret("zz112233445566778899aabbccddeeff00112233445566778899aabbccddeeff") == null);
    try std.testing.expect(parseSecret(hex ++ "00") == null);
}

test "fanout adapter wire message round-trips through JSON" {
    const allocator = std.testing.allocator;
    const wire = Wire{
        .c = "si_userA_userB",
        .s = "srv-1",
        .n = true,
        .u = &.{ "userA", "userB" },
        .m = .{
            .sendID = "userA",
            .recvID = "userB",
            .serverMsgID = "srv-1",
            .content = "{\"content\":\"hi\"}",
            .seq = 7,
            .sendTime = 1_700_000_000_000,
            .contentType = 101,
            .sessionType = 1,
        },
    };
    const json = try std.json.Stringify.valueAlloc(allocator, wire, .{});
    defer allocator.free(json);

    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const parsed = try std.json.parseFromSlice(Wire, arena.allocator(), json, .{ .ignore_unknown_fields = true });
    defer parsed.deinit();
    try std.testing.expectEqualStrings("si_userA_userB", parsed.value.c);
    try std.testing.expect(parsed.value.n);
    try std.testing.expectEqual(@as(usize, 2), parsed.value.u.len);
    try std.testing.expectEqualStrings("userB", parsed.value.u[1]);
    try std.testing.expectEqualStrings("{\"content\":\"hi\"}", parsed.value.m.?.content);
    try std.testing.expectEqual(@as(i64, 7), parsed.value.m.?.seq);
}
