//! Phase 2 of the connection/business split (see docs/architecture-split.md):
//! WS client frames travel over the zmodu cluster bus instead of running
//! the business handler in the comet process.
//!
//! Topics (JSON envelopes, one frame each):
//!   * `zim_req` — comet → logic: `{o: origin node, l: logic node,
//!     cid: conn id, uid: user id, rid: reqIdentifier, mi: msgIncr,
//!     op: operationID, d: base64(protobuf data), gob/gz/bg/pf: client
//!     flags}`. Published by the comet side (`publishRequest`).
//!   * `zim_resp_<origin>` — logic → comet: captured wire frames for the
//!     originating connection, captured peer frames (RTC signals), and
//!     connection-state patches (background / logout) the handler applied
//!     to its virtual client.
//!
//! How a request is processed on the logic node: a virtual `WSClient` is
//! built from the envelope flags with a capture buffer attached, the
//! registered logic handler (websocket/root.zig's reqIdentifier dispatch)
//! runs against it, and every `sendFrame`/`sendToAuthenticatedPeers` call
//! is recorded instead of touching a socket. The comet replays the
//! recorded frames verbatim, so GOB/gzip encoding is decided exactly once.
//!
//! Concurrency: `zim_req` is a cluster broadcast, so every bus subscriber
//! sees every request and drops the ones whose `l` target is not itself —
//! exactly one logic node handles each frame. Requests are sharded by
//! conn_id onto single-threaded workers, preserving per-connection order
//! (the inline path's fiber order) without blocking the bus read fiber:
//! the topic handler only parses + enqueues, workers do the DB work.
//!
//! Delivery semantics inherit the bus contract: at-most-once with a
//! bounded drop-oldest outbox. A dropped request surfaces as a client
//! timeout and is reconciled by the SDK's GetMaxSeq/pull resync — the
//! same contract the fanout push path already runs under.
//!
//! Transport registration is dependency-inverted: `ws_fanout_zmodu` owns
//! the bus and registers publish/subscribe/node-id functions here at init,
//! so this file imports no cluster implementation. Without registration
//! (fanout = "postgres") bus mode logs a warning and stays inline.

const std = @import("std");
const core = @import("core");
const config_mod = @import("../../config/api.zig");
const model = @import("../protocol/model.zig");
const conn = @import("ws_conn.zig");

pub const req_topic = "zim_req";
pub const resp_topic_prefix = "zim_resp_";
/// Phase 3: comet → logic presence reports `{o: node, u: user, on: bool,
/// pf: platform}` for connections the comet terminates. The logic node
/// owns the presence write (`user.setOnline` + subscriber fan-out).
pub const presence_topic = "zim_presence";
/// Cross-comet signal delivery: the logic node re-publishes captured peer
/// frames (RTC 1004) here so comets other than the origin deliver them to
/// their local participants. The origin comet skips its own topic copy —
/// it already received the frames via `zim_resp_<origin>`.
pub const signal_topic = "zim_signal";

/// Bus topic handler. `payload` borrows the bus's receive buffer and is
/// only valid for the duration of the call — handlers that retain data
/// must copy it (the req handler dupes into the work queue).
pub const EventHandler = *const fn (topic: []const u8, source_node: []const u8, payload: []const u8) void;
pub const PublishFn = *const fn (topic: []const u8, payload: []const u8) anyerror!void;
pub const SubscribeFn = *const fn (topic: []const u8, handler: EventHandler) anyerror!void;
pub const NodeIdFn = *const fn () []const u8;
/// True when the bus knows the peer (registry entry + outbox exist, even
/// while its dial is still in flight — publishes then queue and drain on
/// connect). False means a publish would fan out to nobody and vanish.
pub const PeerKnownFn = *const fn (node_id: []const u8) bool;

/// The business reqIdentifier dispatch (websocket/root.zig). Registered at
/// module init; invoked on logic workers against a virtual client.
pub const LogicHandler = *const fn (client: *model.WSClient, req_id: i32, msg_incr: []const u8, operation_id: []const u8, data_bytes: []const u8) void;

/// Applied on the comet when a resp patch logs a connection out and it was
/// the user's last one (websocket/root.zig: `user.setOnline(id, false)`).
pub const LogoutHandler = *const fn (user_id: []const u8) void;

/// Logic-side presence sink (websocket/root.zig): a peer comet reported a
/// connection online/offline; the handler owns the DB write + subscriber
/// push exactly like the embedded emitUserStatus path.
pub const PresenceHandler = *const fn (user_id: []const u8, online: bool, platform_id: i32) void;

var g_publish: ?PublishFn = null;
var g_subscribe: ?SubscribeFn = null;
var g_node_id_fn: ?NodeIdFn = null;
var g_peer_known_fn: ?PeerKnownFn = null;
var g_logic_handler: ?LogicHandler = null;
var g_logout_handler: ?LogoutHandler = null;
var g_presence_handler: ?PresenceHandler = null;

/// Register the cluster-bus transport. Called by ws_fanout_zmodu once its
/// bus is up; a no-op registration simply never happens in postgres mode.
pub fn registerTransport(publish: PublishFn, subscribe: SubscribeFn, node_id: NodeIdFn, peer_known: PeerKnownFn) void {
    g_publish = publish;
    g_subscribe = subscribe;
    g_node_id_fn = node_id;
    g_peer_known_fn = peer_known;
}

pub fn setLogicHandler(handler: LogicHandler) void {
    g_logic_handler = handler;
}

pub fn setLogoutHandler(handler: LogoutHandler) void {
    g_logout_handler = handler;
}

pub fn setPresenceHandler(handler: PresenceHandler) void {
    g_presence_handler = handler;
}

// ── state ────────────────────────────────────────────────────────────────

const shard_count = 4;
/// Bus frames cap at 1 MiB; keep envelopes comfortably below so a large
/// (but legal) client payload falls back to inline instead of vanishing.
const max_envelope_bytes = 900_000;

var g_ready = false;
var g_running = std.atomic.Value(bool).init(false);
var g_allocator: std.mem.Allocator = undefined;
var g_node_id: []u8 = &.{};
var g_logic_node: []u8 = &.{};
/// Role split (Phase 3): a node is a *logic* endpoint when its configured
/// target is itself (or unset); a node whose `ws_logic_node` names a peer
/// is a pure *comet* — it publishes requests and replays responses but
/// subscribes to no logic workers and handles no frames.
var g_is_logic = true;

/// True when bus dispatch is fully wired (subscribed + workers running).
/// The comet side checks this per frame and falls back to inline (`false`
/// from `publishRequest`) whenever the bus is unavailable — availability
/// first, the split second.
pub fn shouldDispatchBus() bool {
    return g_ready;
}

const OwnedReq = struct {
    /// Owns every slice below: one arena per queued request, so the
    /// enqueue path needs no per-field unwind on OOM.
    arena: *std.heap.ArenaAllocator,
    origin: []u8,
    conn_id: u64,
    user_id: []u8,
    req_id: i32,
    msg_incr: []u8,
    operation_id: []u8,
    data: []u8,
    is_gob: bool,
    compression_gzip: bool,
    is_background: bool,
    platform_id: i32,

    fn deinit(self: *OwnedReq) void {
        const arena = self.arena;
        arena.deinit();
        g_allocator.destroy(arena);
    }
};

const Shard = struct {
    mutex: std.atomic.Mutex = .unlocked,
    queue: std.ArrayList(OwnedReq) = .empty,
};

var g_shards: [shard_count]Shard = .{ .{}, .{}, .{}, .{} };
var g_threads: [shard_count]?std.Thread = .{ null, null, null, null };

fn lockShard(shard: *Shard) void {
    while (!shard.mutex.tryLock()) std.atomic.spinLoopHint();
}

pub fn init() !void {
    const allocator = core.getGlobalAllocator();
    g_allocator = allocator;

    const cfg = config_mod.getConfig();
    if (!std.mem.eql(u8, cfg.gateway.ws_dispatch, "bus")) {
        if (cfg.gateway.ws_dispatch.len > 0 and !std.mem.eql(u8, cfg.gateway.ws_dispatch, "inline")) {
            core.logJson(.{
                .event = "ws_dispatch_unknown",
                .module = "ws_bus",
                .level = "warn",
                .requested = cfg.gateway.ws_dispatch,
                .using = "inline",
            });
        }
        return;
    }

    const publish_fn = g_publish orelse {
        core.logJson(.{
            .event = "ws_bus_unavailable",
            .module = "ws_bus",
            .level = "warn",
            .reason = "bus transport not registered ([cluster] fanout must be \"zmodu\") — ws_dispatch stays inline",
        });
        return;
    };
    _ = publish_fn;
    const subscribe_fn = g_subscribe orelse return;
    const node_id_fn = g_node_id_fn orelse return;

    g_node_id = try allocator.dupe(u8, node_id_fn());
    errdefer allocator.free(g_node_id);
    if (cfg.gateway.ws_logic_node.len > 0) {
        g_logic_node = try allocator.dupe(u8, cfg.gateway.ws_logic_node);
        g_is_logic = std.mem.eql(u8, g_logic_node, g_node_id);
    } else {
        g_logic_node = try allocator.dupe(u8, g_node_id);
        g_is_logic = true;
    }
    errdefer allocator.free(g_logic_node);

    if (g_is_logic) try subscribe_fn(req_topic, &onReq);
    const resp_topic = try std.fmt.allocPrint(allocator, "{s}{s}", .{ resp_topic_prefix, g_node_id });
    defer allocator.free(resp_topic);
    try subscribe_fn(resp_topic, &onResp);
    // Presence is logic-consumed in both roles: a pure comet ignores its
    // own loopback reports (origin check in onPresence), a logic node
    // (embedded or standalone) applies peer comets' transitions.
    try subscribe_fn(presence_topic, &onPresence);
    // Cross-comet signals: every comet-role/embedded node delivers frames
    // addressed to its local participants; the origin comet skips its own
    // (`onSignal` origin check — resp delivery already covered it).
    try subscribe_fn(signal_topic, &onSignal);

    if (g_is_logic) {
        g_running.store(true, .release);
        for (&g_threads, 0..) |*slot, idx| {
            slot.* = std.Thread.spawn(.{}, workerLoop, .{idx}) catch |err| {
                core.logJson(.{ .event = "ws_bus_worker_spawn_failed", .module = "ws_bus", .level = "error", .shard = idx, .err = @errorName(err) });
                return err;
            };
        }
    }
    g_ready = true;

    core.logJson(.{
        .event = "ws_bus_ready",
        .module = "ws_bus",
        .node = g_node_id,
        .logic_node = g_logic_node,
        .role = if (g_is_logic) "logic" else "comet",
        .shards = shard_count,
    });
}

pub fn deinit() void {
    if (!g_ready) return;
    g_running.store(false, .release);
    for (&g_threads) |*slot| {
        if (slot.*) |t| t.join();
        slot.* = null;
    }
    for (&g_shards) |*shard| {
        for (shard.queue.items) |*req| req.deinit();
        shard.queue.deinit(g_allocator);
    }
    g_ready = false;
    if (g_logic_node.len > 0) g_allocator.free(g_logic_node);
    if (g_node_id.len > 0) g_allocator.free(g_node_id);
    g_logic_node = &.{};
    g_node_id = &.{};
}

// ── wire shapes ──────────────────────────────────────────────────────────

const ReqWire = struct {
    /// origin comet node id
    o: []const u8 = "",
    /// target logic node id
    l: []const u8 = "",
    cid: u64 = 0,
    uid: []const u8 = "",
    rid: i32 = 0,
    mi: []const u8 = "",
    op: []const u8 = "",
    /// base64(protobuf data)
    d: []const u8 = "",
    gob: bool = false,
    gz: bool = false,
    bg: bool = false,
    pf: i32 = 0,
};

const CapturedWire = struct {
    /// frame opcode (1 text / 2 binary, post-gzip)
    x: u8 = 0,
    /// base64 wire payload
    p: []const u8 = "",
};

const PeerWire = struct {
    /// target user id; empty = broadcast to all but `x`
    u: []const u8 = "",
    /// excluded user id (the sender) for the broadcast form
    x: []const u8 = "",
    r: i32 = 0,
    /// base64 SignalResp-style payload bytes
    p: []const u8 = "",
};

const PresenceWire = struct {
    /// reporting comet node id
    o: []const u8 = "",
    u: []const u8 = "",
    on: bool = false,
    pf: i32 = 0,
};

/// One captured peer frame re-published for cross-comet delivery. `p` is
/// already base64 (reused from the resp envelope's peer wires).
const SignalWire = struct {
    /// origin comet node id (the node whose resp carries the same frames)
    o: []const u8 = "",
    /// target user id; empty = broadcast to all but `x`
    u: []const u8 = "",
    x: []const u8 = "",
    r: i32 = 0,
    p: []const u8 = "",
};

const RespWire = struct {
    /// origin comet node id (resp routing key)
    o: []const u8 = "",
    cid: u64 = 0,
    rid: i32 = 0,
    mi: []const u8 = "",
    op: []const u8 = "",
    f: []const CapturedWire = &.{},
    peers: []const PeerWire = &.{},
    auth_changed: bool = false,
    auth: bool = true,
    bg_changed: bool = false,
    bg: bool = false,
};

fn b64Encode(allocator: std.mem.Allocator, bytes: []const u8) ![]u8 {
    const encoder = std.base64.standard.Encoder;
    const buf = try allocator.alloc(u8, encoder.calcSize(bytes.len));
    // `encode` writes into `buf` and returns it as a const slice; the
    // mutable buffer is what callers own and free.
    _ = encoder.encode(buf, bytes);
    return buf;
}

fn b64Decode(allocator: std.mem.Allocator, s: []const u8) ![]u8 {
    if (s.len == 0) return allocator.dupe(u8, "");
    const decoder = std.base64.standard.Decoder;
    const len = try decoder.calcSizeForSlice(s);
    const buf = try allocator.alloc(u8, len);
    errdefer allocator.free(buf);
    try decoder.decode(buf, s);
    return buf;
}

// ── comet side: publish ──────────────────────────────────────────────────

/// Serialize one client frame onto `zim_req`. Returns false when the frame
/// must run inline instead (bus down, oversized envelope, publish error) —
/// the caller keeps the pre-bus behavior in every failure mode.
pub fn publishRequest(
    client: *model.WSClient,
    req_id: i32,
    msg_incr: []const u8,
    operation_id: []const u8,
    data_bytes: []const u8,
) bool {
    if (!g_ready) return false;
    const publish_fn = g_publish orelse return false;

    // Remote-logic publishes to a peer the bus has no entry for yet (its
    // dial hasn't been attempted/settled) fan out to nobody and vanish —
    // the client would hang until its own timeout. Fail fast instead:
    // embedded nodes fall back inline, a pure comet answers 3001. Once
    // the entry exists (even mid-dial) the outbox queues the frame.
    if (!std.mem.eql(u8, g_logic_node, g_node_id)) {
        if (g_peer_known_fn) |known| {
            if (!known(g_logic_node)) {
                core.logJson(.{ .event = "ws_bus_logic_unreachable", .module = "ws_bus", .level = "warn", .logic = g_logic_node, .cid = client.conn_id, .rid = req_id });
                return false;
            }
        }
    }
    const allocator = core.getGlobalAllocator();

    const data_b64 = b64Encode(allocator, data_bytes) catch return false;
    defer allocator.free(data_b64);

    const wire = ReqWire{
        .o = g_node_id,
        .l = g_logic_node,
        .cid = client.conn_id,
        .uid = client.user_id,
        .rid = req_id,
        .mi = msg_incr,
        .op = operation_id,
        .d = data_b64,
        .gob = client.is_gob_client,
        .gz = client.compression_gzip,
        .bg = client.is_background,
        .pf = client.platform_id,
    };
    const json = std.json.Stringify.valueAlloc(allocator, wire, .{}) catch return false;
    defer allocator.free(json);
    if (json.len > max_envelope_bytes) {
        core.logJson(.{ .event = "ws_bus_envelope_too_large", .module = "ws_bus", .level = "warn", .cid = client.conn_id, .rid = req_id, .size = json.len });
        return false;
    }
    publish_fn(req_topic, json) catch |err| {
        core.logJson(.{ .event = "ws_bus_publish_failed", .module = "ws_bus", .level = "warn", .err = @errorName(err), .cid = client.conn_id, .rid = req_id });
        return false;
    };
    return true;
}

// ── bus req intake (fast path: parse + enqueue only) ─────────────────────

fn onReq(topic: []const u8, source_node: []const u8, payload: []const u8) void {
    _ = topic;
    _ = source_node; // self-published requests are handled too (loopback logic)

    var arena = std.heap.ArenaAllocator.init(g_allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const parsed = std.json.parseFromSlice(ReqWire, a, payload, .{ .ignore_unknown_fields = true }) catch return;
    defer parsed.deinit();
    const w = parsed.value;

    if (w.cid == 0) return;
    // Cluster broadcast: only the targeted logic node runs this frame.
    // The envelope target must match this node's *identity* — NOT its
    // configured ws_logic_node (that is where this node's comet sends;
    // a comet pointed at a remote logic would otherwise handle its own
    // frames locally and silently defeat the split).
    if (!std.mem.eql(u8, w.l, g_node_id)) return;

    const data = b64Decode(a, w.d) catch return;

    const req_arena = g_allocator.create(std.heap.ArenaAllocator) catch return;
    errdefer g_allocator.destroy(req_arena);
    req_arena.* = std.heap.ArenaAllocator.init(g_allocator);
    errdefer req_arena.deinit();
    const ra = req_arena.allocator();

    var req = OwnedReq{
        .arena = req_arena,
        .origin = ra.dupe(u8, w.o) catch return,
        .conn_id = w.cid,
        .user_id = ra.dupe(u8, w.uid) catch return,
        .req_id = w.rid,
        .msg_incr = ra.dupe(u8, w.mi) catch return,
        .operation_id = ra.dupe(u8, w.op) catch return,
        .data = ra.dupe(u8, data) catch return,
        .is_gob = w.gob,
        .compression_gzip = w.gz,
        .is_background = w.bg,
        .platform_id = w.pf,
    };
    const shard = &g_shards[@as(usize, @intCast(req.conn_id % shard_count))];
    lockShard(shard);
    shard.queue.append(g_allocator, req) catch {
        shard.mutex.unlock();
        req.deinit();
        core.logJson(.{ .event = "ws_bus_enqueue_failed", .module = "ws_bus", .level = "error", .cid = w.cid });
        return;
    };
    shard.mutex.unlock();
}

fn workerLoop(idx: usize) void {
    var shard = &g_shards[idx];
    while (g_running.load(.acquire)) {
        var next: ?OwnedReq = blk: {
            lockShard(shard);
            defer shard.mutex.unlock();
            if (shard.queue.items.len == 0) break :blk null;
            break :blk shard.queue.orderedRemove(0);
        };
        if (next) |*req| {
            processReq(req);
            req.deinit();
        } else {
            std.Io.sleep(core.getIo(), .{ .nanoseconds = 1_000_000 }, .real) catch {};
        }
    }
}

fn processReq(req: *OwnedReq) void {
    const handler = g_logic_handler orelse {
        core.logJson(.{ .event = "ws_bus_no_logic_handler", .module = "ws_bus", .level = "error", .cid = req.conn_id });
        return;
    };
    const publish_fn = g_publish orelse return;

    var arena = std.heap.ArenaAllocator.init(g_allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const capbuf = a.create(model.CaptureBuffer) catch return;
    capbuf.* = .{ .allocator = a };
    const peercap = a.create(model.PeerCapture) catch return;
    peercap.* = .{ .allocator = a };

    const vclient = a.create(model.WSClient) catch return;
    vclient.* = .{
        .stream = undefined,
        .framer = null,
        .user_id = req.user_id,
        .is_authenticated = true,
        .platform_id = req.platform_id,
        .is_background = req.is_background,
        .is_gob_client = req.is_gob,
        .compression_gzip = req.compression_gzip,
        .conn_id = req.conn_id,
        .capture = capbuf,
    };

    {
        // Logic workers have no HTTP/WS-fiber request arena: make service
        // results (message rows, conversation lookups, protobuf scans) land
        // in this request arena instead of the global allocator.
        const previous = core.getRequestAllocator();
        core.setRequestAllocator(a);
        defer core.setRequestAllocator(previous);
        model.setPeerCapture(peercap);
        defer model.setPeerCapture(null);
        handler(vclient, req.req_id, req.msg_incr, req.operation_id, req.data);
    }

    var frame_wires = a.alloc(CapturedWire, capbuf.frames.items.len) catch return;
    for (capbuf.frames.items, 0..) |f, i| {
        frame_wires[i] = .{ .x = f.opcode, .p = b64Encode(a, f.payload) catch return };
    }
    var peer_wires = a.alloc(PeerWire, peercap.frames.items.len) catch return;
    for (peercap.frames.items, 0..) |f, i| {
        peer_wires[i] = .{
            .u = f.user_id,
            .x = f.except_user_id,
            .r = f.req_id,
            .p = b64Encode(a, f.payload) catch return,
        };
    }

    const resp = RespWire{
        .o = req.origin,
        .cid = req.conn_id,
        .rid = req.req_id,
        .mi = req.msg_incr,
        .op = req.operation_id,
        .f = frame_wires,
        .peers = peer_wires,
        .auth_changed = vclient.is_authenticated != true,
        .auth = vclient.is_authenticated,
        .bg_changed = vclient.is_background != req.is_background,
        .bg = vclient.is_background,
    };
    const json = std.json.Stringify.valueAlloc(a, resp, .{}) catch return;
    const topic = std.fmt.allocPrint(a, "{s}{s}", .{ resp_topic_prefix, req.origin }) catch return;
    publish_fn(topic, json) catch |err| {
        core.logJson(.{ .event = "ws_bus_resp_publish_failed", .module = "ws_bus", .level = "warn", .err = @errorName(err), .cid = req.conn_id, .rid = req.req_id });
        return;
    };

    // Cross-comet signals: peer frames (RTC 1004) captured here are also
    // re-published on `zim_signal` so comets holding the participants
    // deliver them. Skipped when the origin is this node (loopback): the
    // resp above already delivered them locally, and republishing would
    // double-deliver.
    if (peer_wires.len > 0 and !std.mem.eql(u8, req.origin, g_node_id)) {
        for (peer_wires) |pw| {
            const sig = SignalWire{ .o = req.origin, .u = pw.u, .x = pw.x, .r = pw.r, .p = pw.p };
            const sig_json = std.json.Stringify.valueAlloc(a, sig, .{}) catch continue;
            publish_fn(signal_topic, sig_json) catch |err| {
                core.logJson(.{ .event = "ws_bus_signal_publish_failed", .module = "ws_bus", .level = "warn", .err = @errorName(err), .cid = req.conn_id, .rid = req.req_id });
            };
        }
    }
    core.logJson(.{ .event = "ws_bus_handled", .module = "ws_bus", .cid = req.conn_id, .rid = req.req_id, .frames = frame_wires.len, .peers = peer_wires.len });
}

// ── comet side: resp intake (replay captured frames + patches) ───────────

fn onResp(topic: []const u8, source_node: []const u8, payload: []const u8) void {
    _ = topic;
    _ = source_node; // logic may be this node (loopback) or a peer

    var arena = std.heap.ArenaAllocator.init(g_allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const parsed = std.json.parseFromSlice(RespWire, a, payload, .{ .ignore_unknown_fields = true }) catch return;
    defer parsed.deinit();
    const w = parsed.value;

    // Subscribed only to our own resp topic; the origin check is belt and
    // braces against a misrouted envelope.
    if (!std.mem.eql(u8, w.o, g_node_id)) return;

    for (w.f) |f| {
        const bytes = b64Decode(a, f.p) catch continue;
        if (!conn.deliverRawToConn(w.cid, f.x, bytes)) {
            // The originating connection is gone (or never was local):
            // the frame is dropped by design, but say so — a handled-but-
            // undelivered response is otherwise invisible in the logs.
            core.logJson(.{ .event = "ws_bus_resp_undelivered", .module = "ws_bus", .level = "warn", .cid = w.cid, .rid = w.rid });
        }
    }
    for (w.peers) |p| {
        const bytes = b64Decode(a, p.p) catch continue;
        if (p.u.len == 0) {
            conn.sendToAuthenticatedPeers(p.x, null, p.r, bytes);
        } else {
            conn.pushBusPayloadToUser(p.u, p.r, bytes);
        }
    }
    if (w.bg_changed) _ = conn.applyBackgroundByConnId(w.cid, w.bg);
    // Logout last: removal from the registry would hide the conn from the
    // frame delivery above.
    if (w.auth_changed and !w.auth) {
        const res = conn.applyLogoutByConnId(w.cid);
        if (res.found and res.last_connection) {
            if (g_logout_handler) |h| h(res.user_id);
            // Standalone comet: the logic node owns the presence write,
            // so report the transition instead of touching its (absent)
            // user service. No-op when no hook is set (embedded mode).
            conn.notifyPresence(false, res.user_id, res.platform_id);
        }
    }
}

// ── presence reports (Phase 3 comet → logic) ─────────────────────────────

/// Publish one presence transition. Called from the comet's ws_conn
/// presence hook; best-effort like every bus publish (a dropped report
/// reconciles on the next connect / GetMaxSeq resync).
pub fn publishPresence(user_id: []const u8, online: bool, platform_id: i32) void {
    if (!g_ready) return;
    const publish_fn = g_publish orelse return;
    const allocator = core.getGlobalAllocator();
    const wire = PresenceWire{ .o = g_node_id, .u = user_id, .on = online, .pf = platform_id };
    const json = std.json.Stringify.valueAlloc(allocator, wire, .{}) catch return;
    defer allocator.free(json);
    publish_fn(presence_topic, json) catch |err| {
        core.logJson(.{ .event = "ws_bus_presence_publish_failed", .module = "ws_bus", .level = "warn", .err = @errorName(err), .user = user_id });
    };
}

fn onPresence(topic: []const u8, source_node: []const u8, payload: []const u8) void {
    _ = topic;
    _ = source_node;
    const handler = g_presence_handler orelse return;

    var arena = std.heap.ArenaAllocator.init(g_allocator);
    defer arena.deinit();
    const parsed = std.json.parseFromSlice(PresenceWire, arena.allocator(), payload, .{ .ignore_unknown_fields = true }) catch return;
    defer parsed.deinit();
    const w = parsed.value;

    // Our own reports (embedded loopback or a comet also acting as logic)
    // were already applied through the in-process path.
    if (std.mem.eql(u8, w.o, g_node_id)) return;
    handler(w.u, w.on, w.pf);
}

// ── cross-comet signal delivery ──────────────────────────────────────────

fn onSignal(topic: []const u8, source_node: []const u8, payload: []const u8) void {
    _ = topic;
    _ = source_node;

    var arena = std.heap.ArenaAllocator.init(g_allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const parsed = std.json.parseFromSlice(SignalWire, a, payload, .{ .ignore_unknown_fields = true }) catch return;
    defer parsed.deinit();
    const w = parsed.value;

    // The origin comet already delivered these frames via its resp
    // envelope; delivering again here would duplicate every signal.
    if (std.mem.eql(u8, w.o, g_node_id)) return;

    const bytes = b64Decode(a, w.p) catch return;
    if (w.u.len == 0) {
        conn.sendToAuthenticatedPeers(w.x, null, w.r, bytes);
    } else {
        conn.pushBusPayloadToUser(w.u, w.r, bytes);
    }
    core.logJson(.{ .event = "ws_bus_signal_delivered", .module = "ws_bus", .user = w.u, .rid = w.r });
}

// ── tests ────────────────────────────────────────────────────────────────

test "ws_bus req wire round-trips through JSON" {
    const allocator = std.testing.allocator;
    const wire = ReqWire{
        .o = "zim-a",
        .l = "zim-b",
        .cid = 42,
        .uid = "user-1",
        .rid = 1003,
        .mi = "incr-1",
        .op = "op-9",
        .d = "aGVsbG8=", // base64 "hello"
        .gob = true,
        .gz = true,
        .bg = false,
        .pf = 2,
    };
    const json = try std.json.Stringify.valueAlloc(allocator, wire, .{});
    defer allocator.free(json);

    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const parsed = try std.json.parseFromSlice(ReqWire, arena.allocator(), json, .{ .ignore_unknown_fields = true });
    defer parsed.deinit();
    try std.testing.expectEqualStrings("zim-a", parsed.value.o);
    try std.testing.expectEqualStrings("zim-b", parsed.value.l);
    try std.testing.expectEqual(@as(u64, 42), parsed.value.cid);
    try std.testing.expectEqual(@as(i32, 1003), parsed.value.rid);
    try std.testing.expectEqualStrings("aGVsbG8=", parsed.value.d);
    try std.testing.expect(parsed.value.gob and parsed.value.gz);
    try std.testing.expectEqual(@as(i32, 2), parsed.value.pf);
}

test "virtual client capture records wire frames instead of a socket" {
    const allocator = std.testing.allocator;
    try core.init(allocator, std.testing.io);
    defer core.deinit();

    var capbuf = model.CaptureBuffer{ .allocator = allocator };
    defer {
        for (capbuf.frames.items) |f| allocator.free(f.payload);
        capbuf.frames.deinit(allocator);
    }

    var client = model.WSClient{
        .stream = undefined,
        .framer = null,
        .user_id = "user-1",
        .is_authenticated = true,
        .capture = &capbuf,
    };

    try client.sendText("hello");
    try client.sendBinary(&.{ 0x01, 0x02 });

    try std.testing.expectEqual(@as(usize, 2), capbuf.frames.items.len);
    try std.testing.expectEqual(@as(u8, 0x1), capbuf.frames.items[0].opcode);
    try std.testing.expectEqualStrings("hello", capbuf.frames.items[0].payload);
    try std.testing.expectEqual(@as(u8, 0x2), capbuf.frames.items[1].opcode);
    try std.testing.expectEqualSlices(u8, &.{ 0x01, 0x02 }, capbuf.frames.items[1].payload);
}
