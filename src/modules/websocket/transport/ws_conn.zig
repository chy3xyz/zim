//! WebSocket connection layer — pure transport.
//!
//! Owns everything socket-shaped: HTTP/WS server lifecycle, handshake +
//! token auth, per-IP rate limiting, the in-memory client registry, frame
//! encode/decode helpers, push delivery and the per-peer online-subscriber
//! table. Imports **no business modules** (message/friend/group/service are
//! forbidden here): client frames are handed to a handler registered by the
//! business orchestrator (`websocket.zig`) via `setClientMessageHandler`.
//!
//! This seam is what makes the goim-style comet split (Phase 3) an
//! incremental change: `ws_conn` is the module a standalone comet binary
//! reuses verbatim, while the handler is replaced by a bus round-trip.

const std = @import("std");
const zmodu = @import("zmodu");
const core = @import("core");
const config_mod = @import("../../config/api.zig");
const auth_mod = @import("../../auth/api.zig");
const user_mod = @import("../../user/api.zig");
const sdkws = @import("sdkws");
const gob = @import("../../gob.zig");
const gzip_codec = @import("../protocol/gzip.zig");
const model = @import("../protocol/model.zig");

pub const WSClient = model.WSClient;
pub const MessageKind = zmodu.im.WsFrameKind;

/// Client frame handler — registered by the business orchestrator.
/// Receives the (possibly gzip-decompressed) payload and its frame kind.
pub var client_message_handler: ?*const fn (*WSClient, []const u8, MessageKind) void = null;

pub fn setClientMessageHandler(handler: *const fn (*WSClient, []const u8, MessageKind) void) void {
    client_message_handler = handler;
}

/// Presence hook (Phase 3 split): when set (standalone comet binary), the
/// connection layer reports online/offline transitions here instead of
/// writing the user table directly — the logic node owns that write. When
/// null (embedded mode), behavior is exactly as before: core event-bus
/// emit + direct `user.setOnline` in onClose.
pub var presence_hook: ?*const fn (online: bool, user_id: []const u8, platform_id: i32) void = null;

pub fn setPresenceHook(hook: *const fn (online: bool, user_id: []const u8, platform_id: i32) void) void {
    presence_hook = hook;
}

pub fn notifyPresence(online: bool, user_id: []const u8, platform_id: i32) void {
    if (presence_hook) |h| h(online, user_id, platform_id);
}

/// OpenIM terminal class for a platform id (see protocol/constant).
pub fn platformClass(platform_id: i32) []const u8 {
    return switch (platform_id) {
        1, 2 => "Mobile",
        3, 4, 7 => "PC",
        5 => "Web",
        6 => "MiniWeb",
        8, 9 => "Pad",
        10 => "Admin",
        11 => "HarmonyOS",
        else => "Other",
    };
}

/// OpenIM multi-terminal login policy (aligned with Go ws_server.go):
/// decides whether an EXISTING connection should be kicked by a new login.
pub fn shouldKickOld(policy: u8, existing_platform: i32, new_platform: i32, same_platform_exists: bool) bool {
    const existing_class = platformClass(existing_platform);
    const new_class = platformClass(new_platform);
    switch (policy) {
        0 => return false, // DefaultNotKick
        1 => return same_platform_exists, // AllLoginButSameTermKick
        2 => return true, // SingleTerminalLogin
        3 => { // WebAndOther: web coexists; non-web kicks old non-PC on same platform
            if (std.mem.eql(u8, new_class, "Web")) return false;
            return same_platform_exists and !std.mem.eql(u8, existing_class, "PC");
        },
        4 => return std.mem.eql(u8, existing_class, new_class), // AllLoginButSameClassKick
        5 => { // PCAndOther: PC coexists; others kick old non-PC on same platform
            if (std.mem.eql(u8, new_class, "PC")) return false;
            return same_platform_exists and !std.mem.eql(u8, existing_class, "PC");
        },
        else => return same_platform_exists, // 6 Customize falls back to same-terminal
    }
}

// Global Io instance
var g_io: std.Io = undefined;

// Global client registry
var g_clients_mutex: std.atomic.Mutex = .unlocked;
var g_clients: std.StringHashMap(std.ArrayList(*WSClient)) = undefined;
var g_initialized = false;

// Per-IP handshake rate limit (anti connection-flood). Configurable because a
// corporate NAT can legitimately exceed 30 handshakes/s.
const DEFAULT_HANDSHAKES_PER_IP_WINDOW: u32 = 30; // per second
const HandshakeWindow = struct { count: u32, window: i64 };
var g_hs_windows: std.StringHashMap(HandshakeWindow) = undefined;
var g_hs_init = false;

/// Monotonic connection-id source (Phase 2 bus dispatch). Ids only need to
/// be unique within this process — bus envelopes carry the origin node id
/// alongside, so collisions across replicas are impossible by construction.
var g_conn_counter = std.atomic.Value(u64).init(1);

pub fn allowHandshake(ip: []const u8) bool {
    lockMutex();
    defer g_clients_mutex.unlock();
    if (!g_hs_init) {
        g_hs_windows = std.StringHashMap(HandshakeWindow).init(core.getGlobalAllocator());
        g_hs_init = true;
    }
    const now = core.unixNowSeconds();
    const gop = g_hs_windows.getOrPut(ip) catch return false;
    if (!gop.found_existing) {
        // StringHashMap stores keys by reference — dupe caller-owned ip so
        // deinit can free it (a literal would crash on free).
        gop.key_ptr.* = core.getGlobalAllocator().dupe(u8, ip) catch return false;
        gop.value_ptr.* = .{ .count = 0, .window = now };
    }
    if (gop.value_ptr.window != now) {
        gop.value_ptr.window = now;
        gop.value_ptr.count = 0;
    }
    gop.value_ptr.count += 1;
    const configured = config_mod.getConfig().gateway.ws_handshake_rate;
    const limit = if (configured == 0) DEFAULT_HANDSHAKES_PER_IP_WINDOW else configured;
    return gop.value_ptr.count <= limit;
}

pub fn setIo(io: std.Io) void {
    g_io = io;
    model.setIo(io);
}

fn lockMutex() void {
    while (!g_clients_mutex.tryLock()) {
        std.atomic.spinLoopHint();
    }
}

/// Emit user online/offline with the JSON payload shape the async handlers
/// in main.zig expect (`{"user_id":"...","online":true|false}`).
fn emitUserStatus(online: bool, user_id: []const u8, platform_id: i32) void {
    const payload = std.fmt.allocPrint(core.getAllocator(), "{{\"user_id\":\"{s}\",\"online\":{s}}}", .{ user_id, if (online) "true" else "false" }) catch return;
    defer core.getAllocator().free(payload);
    const eb = core.getEventBus();
    if (online) {
        eb.emit(.user_online, "websocket", payload);
    } else {
        eb.emit(.user_offline, "websocket", payload);
    }
    // Standalone-comet mode: the logic node owns presence writes.
    notifyPresence(online, user_id, platform_id);
}

pub fn init() !void {
    g_clients = std.StringHashMap(std.ArrayList(*WSClient)).init(core.getGlobalAllocator());
    g_initialized = true;
    std.log.info("WebSocketModule initialized", .{});
}

pub fn deinit() void {
    // Release handshake rate-limit state FIRST — it is independent of module
    // init (tests may exercise allowHandshake without starting the server).
    if (g_hs_init) {
        var it = g_hs_windows.iterator();
        while (it.next()) |e| core.getGlobalAllocator().free(e.key_ptr.*);
        g_hs_windows.deinit();
        g_hs_init = false;
    }
    if (!g_initialized) return;

    // Stop the accept loop, join the fiber thread (onClose destroys clients),
    // then release the server.
    if (g_ws_server) |*srv| srv.stop();
    if (g_ws_thread) |t| t.join();
    g_ws_thread = null;
    if (g_ws_server) |*srv| srv.deinit();
    g_ws_server = null;
    if (g_ws_buffer_pool) |*pool| pool.deinit();
    g_ws_buffer_pool = null;

    const global = core.getGlobalAllocator();
    {
        lockMutex();
        defer g_clients_mutex.unlock();
        var it = g_clients.iterator();
        while (it.next()) |entry| {
            for (entry.value_ptr.items) |client| {
                if (client.user_id.len > 0) global.free(client.user_id);
                global.destroy(client);
            }
            entry.value_ptr.deinit(global);
            global.free(entry.key_ptr.*);
        }
        g_clients.deinit();
    }
    if (g_online_subscribers_initialized) {
        lockSubMutex();
        defer g_online_subscribers_mutex.unlock();
        var sit = g_online_subscribers.iterator();
        while (sit.next()) |entry| {
            for (entry.value_ptr.items) |sub| global.free(sub);
            entry.value_ptr.deinit(global);
            global.free(entry.key_ptr.*);
        }
        g_online_subscribers.deinit();
        g_online_subscribers_initialized = false;
    }
    g_initialized = false;
    std.log.info("WebSocketModule deinitialized", .{});
}

// ============================================================
// zmodu http.Server + ws_routes transport. The frame-level auth
// (handshake token), the shared 4 KiB buffer pool and the per-IP
// handshake limiter all live here; business dispatch is delegated.
// ============================================================

var g_ws_server: ?zmodu.http.Server = null;
var g_ws_thread: ?std.Thread = null;
/// Shared 4 KiB WS read-buffer pool; must outlive `g_ws_server` (the server
/// holds a pointer). Initialized before `runInBackground`, freed after `deinit`.
var g_ws_buffer_pool: ?zmodu.im.BufferPool = null;

pub fn startServer(io: std.Io, allocator: std.mem.Allocator, port: u16) !void {
    const cfg = config_mod.getConfig().gateway;
    // Hard cap + shed: an accept flood must not exhaust fds/memory. `.unavailable`
    // answers HTTP 503 so clients see an explicit rejection, not a silent close.
    g_ws_server = zmodu.http.Server.initWithConfig(io, allocator, .{
        .port = port,
        .max_connections = cfg.ws_max_connections,
        .over_limit_response = .unavailable,
        .header_timeout_ms = 10_000,
        // WS connections are long-lived; the keep-alive budget must not reap
        // idle sockets (0 inherits the header budget for HTTP only).
        .idle_timeout_ms = 0,
        .ws_write_timeout_ms = 5_000,
        .socket_buffer_bytes = 2048,
    });
    var server = &g_ws_server.?;
    // Shared 4 KiB WS read-buffer pool (#14): buffers are reused across
    // connections, so per-connection buffer churn is bounded instead of
    // allocating/freeing 4 KiB per live socket. 0 keeps per-connection alloc.
    // **Default 0**: `BufferPool.acquire` uses a cancelable mutex — under
    // contention the wait can surface `error.Canceled`, and the read loop
    // treats any pool error as fatal (closes the connection). Keep 0 until
    // zmodu makes the acquire non-cancelable.
    if (cfg.ws_buffer_pool > 0) {
        g_ws_buffer_pool = zmodu.im.BufferPool.init(allocator, io, cfg.ws_buffer_pool);
        server.setWsBufferPool(&g_ws_buffer_pool.?);
    }
    // zmodu v0.40 removed Server.group()/RouteGroup — runtime WS registration
    // now rides the ComptimeRouter Scoped face (catalog unused for ws routes).
    const WsState = struct {};
    var ws_state = WsState{};
    var router = zmodu.http.Router(WsState).init(io, allocator, server, &ws_state);
    var scoped = router.scope("");
    try scoped.ws("", onConnect, onMessage, onClose, null);
    g_ws_thread = try server.runInBackground();
    std.log.info(
        "WebSocket server started on ws://0.0.0.0:{d} (zmodu ws_routes, max_connections={d}, buffer_pool={d})",
        .{ port, cfg.ws_max_connections, cfg.ws_buffer_pool },
    );
}

/// Handshake credentials. OpenIM clients use three shapes:
///   - `?v=<base64url(JSON{userID,token,platformID,compression,...})>` (v3 SDK)
///   - `?userID=...&token=...&platformID=n` (older official clients)
///   - `?sendID=...&token=...&platformID=n` (legacy zim SDK)
const Handshake = struct {
    token: []u8,
    user_id: []u8,
    platform_id: i32,
    compression: []u8,

    fn deinit(self: Handshake, allocator: std.mem.Allocator) void {
        allocator.free(self.token);
        allocator.free(self.user_id);
        allocator.free(self.compression);
    }
};

fn parseHandshake(allocator: std.mem.Allocator, ctx: *zmodu.http.Context) ?Handshake {
    if (ctx.queryParam("v")) |v| {
        const decoded_len = std.base64.url_safe_no_pad.Decoder.calcSizeForSlice(v) catch |e| {
            std.log.warn("[WebSocket] v calc failed: {s} len={d} head={s}", .{ @errorName(e), v.len, v[0..@min(v.len, 24)] });
            return null;
        };
        const decoded = allocator.alloc(u8, decoded_len) catch return null;
        defer allocator.free(decoded);
        std.base64.url_safe_no_pad.Decoder.decode(decoded, v) catch |e| {
            std.log.warn("[WebSocket] v decode failed: {s}", .{@errorName(e)});
            return null;
        };
        var parsed = std.json.parseFromSlice(std.json.Value, allocator, decoded, .{}) catch |e| {
            std.log.warn("[WebSocket] v json failed: {s} body={s}", .{ @errorName(e), decoded[0..@min(decoded.len, 200)] });
            return null;
        };
        defer parsed.deinit();
        if (parsed.value != .object) return null;
        const obj = parsed.value.object;
        const token = if (obj.get("token")) |t| t.string else return null;
        const user_id = if (obj.get("userID")) |u| u.string else if (obj.get("sendID")) |s| s.string else return null;
        const platform_id: i32 = if (obj.get("platformID")) |p| switch (p) {
            .integer => |i| @intCast(i),
            .float => |f| @intFromFloat(f),
            else => 0,
        } else 0;
        const compression = if (obj.get("compression")) |c| c.string else "";
        return .{
            .token = allocator.dupe(u8, token) catch return null,
            .user_id = allocator.dupe(u8, user_id) catch return null,
            .platform_id = platform_id,
            .compression = allocator.dupe(u8, compression) catch return null,
        };
    }

    const token = ctx.queryParam("token") orelse return null;
    const user_id = ctx.queryParam("sendID") orelse ctx.queryParam("userID") orelse return null;
    const platform_id: i32 = if (ctx.queryParam("platformID")) |p|
        std.fmt.parseInt(i32, p, 10) catch 0
    else
        0;
    const compression = ctx.queryParam("compression") orelse ctx.header("compression") orelse "";
    return .{
        .token = allocator.dupe(u8, token) catch return null,
        .user_id = allocator.dupe(u8, user_id) catch return null,
        .platform_id = platform_id,
        .compression = allocator.dupe(u8, compression) catch return null,
    };
}

fn onConnect(ctx: *zmodu.http.Context, framer: *anyopaque) ?*anyopaque {
    // Per-IP handshake rate limit — reject floods before token work.
    const client_ip = zmodu.http.RequestUtil.getRealIp(ctx);
    if (!allowHandshake(client_ip)) {
        std.log.warn("[WebSocket] Handshake rate-limited for {s}", .{client_ip});
        return null;
    }
    const stream = ctx.stream orelse {
        std.log.warn("[WebSocket] handshake without stream", .{});
        return null;
    };
    const handshake = parseHandshake(core.getAllocator(), ctx) orelse return null;
    defer handshake.deinit(core.getAllocator());

    const claims = auth_mod.parseToken(handshake.token) catch |e| {
        std.log.warn("[WebSocket] handshake token rejected: {s}", .{@errorName(e)});
        return null;
    };
    defer {
        core.getAllocator().free(claims.token);
        core.getAllocator().free(claims.user_id);
    }
    if (!std.mem.eql(u8, claims.user_id, handshake.user_id)) {
        std.log.warn("[WebSocket] handshake identity mismatch: token={s} query={s}", .{ claims.user_id, handshake.user_id });
        return null;
    }
    const platform_id = handshake.platform_id;
    const compression = handshake.compression;
    const send_id = handshake.user_id;

    const global = core.getGlobalAllocator();
    const client = global.create(WSClient) catch return null;
    client.* = .{
        .stream = stream,
        .framer = framer,
        .platform_id = platform_id,
        .compression_gzip = std.mem.eql(u8, compression, "gzip"),
        // `compression=gzip` is the official SDK's GOB transport. Marking it
        // at handshake time matters because server-initiated frames (2100
        // ServerConfig, 2001 pushes) can arrive before the client sends its
        // first binary request — a passive connection must still get GOB.
        .is_gob_client = std.mem.eql(u8, compression, "gzip"),
    };
    client.conn_id = g_conn_counter.fetchAdd(1, .monotonic);

    // The registry key and the client's own copy must be separate allocations:
    // onClose frees `client.user_id`, and the map key must outlive the socket.
    const user_id_copy = global.dupe(u8, send_id) catch {
        global.destroy(client);
        return null;
    };
    const client_user_id = global.dupe(u8, send_id) catch {
        global.free(user_id_copy);
        global.destroy(client);
        return null;
    };

    lockMutex();
    defer g_clients_mutex.unlock();

    const login_policy = config_mod.getConfig().gateway.login_policy;
    var same_platform_exists = false;
    if (g_clients.getPtr(user_id_copy)) |client_list| {
        for (client_list.items) |c| {
            if (c.platform_id == platform_id) {
                same_platform_exists = true;
                break;
            }
        }
    }

    if (g_clients.getPtr(user_id_copy)) |client_list| {
        var i: usize = 0;
        while (i < client_list.items.len) {
            const existing = client_list.items[i];
            if (shouldKickOld(login_policy, existing.platform_id, platform_id, same_platform_exists)) {
                const kick_msg = std.fmt.allocPrint(core.getAllocator(), "{{\"reqIdentifier\":{d},\"errCode\":0,\"errMsg\":\"Kicked by new login\",\"data\":\"\"}}", .{model.WSKickOnlineMsg}) catch "";
                defer core.getAllocator().free(kick_msg);
                existing.sendText(kick_msg) catch {};
                if (existing.framer) |f| {
                    const fr: *zmodu.im.WsFramer = @ptrCast(@alignCast(f));
                    fr.writeClose() catch {};
                }
                core.metricWsConnectionDelta(-1);
                _ = client_list.orderedRemove(i);
                std.log.info("[WebSocket] Kicked old connection for user {s} platform {d}", .{ send_id, platform_id });
                continue;
            }
            i += 1;
        }
    }

    const client_list = g_clients.getPtr(user_id_copy) orelse blk: {
        const new_list: std.ArrayList(*WSClient) = .empty;
        g_clients.put(user_id_copy, new_list) catch {
            global.free(user_id_copy);
            global.free(client_user_id);
            global.destroy(client);
            return null;
        };
        break :blk g_clients.getPtr(user_id_copy).?;
    };

    client_list.append(global, client) catch {
        global.free(user_id_copy);
        global.free(client_user_id);
        global.destroy(client);
        return null;
    };
    core.metricWsConnectionDelta(1);

    client.user_id = client_user_id;
    client.is_authenticated = true;
    std.log.info("[WebSocket] User auto-authenticated via handshake token: {s} platform: {d}", .{ send_id, platform_id });

    sendServerConfig(client);

    emitUserStatus(true, user_id_copy, platform_id);
    return client;
}

fn onMessage(session: ?*anyopaque, msg: []const u8, kind: MessageKind) void {
    const client: *WSClient = @ptrCast(@alignCast(session orelse return));
    std.log.info("[WSDBG] onMessage kind={s} len={d} user={s}", .{ @tagName(kind), msg.len, client.user_id });
    switch (kind) {
        .text => {
            if (isTextPing(msg)) {
                client.sendText("{\"type\":\"pong\"}") catch {};
            } else {
                // Bulkhead (RuntimeOptions.max_concurrent): shed load when the
                // WS message pipeline saturates instead of unbounded queuing.
                // Pings bypass the gate (heartbeat must always be answered).
                if (core.getModuleRuntime("websocket")) |rt| {
                    if (!rt.tryEnter()) {
                        model.sendError(client, "Server Busy");
                        return;
                    }
                    defer rt.release();
                }
                dispatch(client, msg, kind);
            }
        },
        .binary => {
            if (!client.is_authenticated) {
                model.sendError(client, "Unauthorized");
                return;
            }
            client.is_gob_client = true;
            if (core.getModuleRuntime("websocket")) |rt| {
                if (!rt.tryEnter()) return;
                defer rt.release();
            }
            var payload = msg;
            var decompressed: ?[]u8 = null;
            defer if (decompressed) |d| core.getAllocator().free(d);
            if (client.compression_gzip) {
                decompressed = gzip_codec.decompress(core.getAllocator(), msg) catch {
                    model.sendError(client, "Invalid gzip payload");
                    return;
                };
                payload = decompressed.?;
            }
            dispatch(client, payload, kind);
        },
    }
}

fn dispatch(client: *WSClient, payload: []const u8, kind: MessageKind) void {
    if (client_message_handler) |handler| {
        // Per-frame request arena: handlers allocate service results and
        // protobuf frames through core.getAllocator(); without an arena on the
        // connection fiber those allocations stay on the global allocator and
        // leak per WS request (discovered by CI smoke shutdown leak audit).
        var arena = std.heap.ArenaAllocator.init(core.getGlobalAllocator());
        defer arena.deinit();
        const previous = core.getRequestAllocator();
        core.setRequestAllocator(arena.allocator());
        defer core.setRequestAllocator(previous);
        handler(client, payload, kind);
    }
}

fn onClose(session: ?*anyopaque) void {
    const client: *WSClient = @ptrCast(@alignCast(session orelse return));
    const global = core.getGlobalAllocator();
    var last_connection = false;
    if (client.is_authenticated and client.user_id.len > 0) {
        lockMutex();
        if (g_clients.getPtr(client.user_id)) |clients| {
            for (clients.items, 0..) |c, i| {
                if (c == client) {
                    _ = clients.orderedRemove(i);
                    core.metricWsConnectionDelta(-1);
                    break;
                }
            }
            last_connection = clients.items.len == 0;
            if (last_connection) {
                if (g_clients.fetchRemove(client.user_id)) |removed| {
                    global.free(removed.key);
                    var list = removed.value;
                    list.deinit(global);
                }
            }
        }
        g_clients_mutex.unlock();
        if (last_connection) {
            // Embedded mode writes presence directly; a standalone comet
            // (presence hook set) reports it to the logic node instead —
            // its user service is never initialized.
            if (presence_hook != null) {
                notifyPresence(false, client.user_id, client.platform_id);
            } else {
                user_mod.setOnline(client.user_id, false);
            }
        }
        client.is_authenticated = false;
    }

    std.log.info("[WebSocket] Connection closed for {s} (last={any})", .{ client.user_id, last_connection });
    if (client.user_id.len > 0) global.free(client.user_id);
    global.destroy(client);
}

/// Mark a client logged out (registry removal only — the caller decides the
/// presence/DB semantics). Returns true when this was the user's last
/// connection.
pub fn markLoggedOut(client: *WSClient) bool {
    var last_connection = false;
    if (client.is_authenticated and client.user_id.len > 0) {
        const global = core.getGlobalAllocator();
        lockMutex();
        if (g_clients.getPtr(client.user_id)) |clients| {
            for (clients.items, 0..) |c, i| {
                if (c == client) {
                    _ = clients.orderedRemove(i);
                    core.metricWsConnectionDelta(-1);
                    break;
                }
            }
            last_connection = clients.items.len == 0;
            if (last_connection) {
                if (g_clients.fetchRemove(client.user_id)) |removed| {
                    global.free(removed.key);
                    var list = removed.value;
                    list.deinit(global);
                }
            }
        }
        g_clients_mutex.unlock();
        client.is_authenticated = false;
    }
    return last_connection;
}

/// Deliver `payload` to every authenticated client of the room participants,
/// excluding the sender. `participants == null` falls back to the legacy
/// broadcast so out-of-band signals keep flowing (Phase 88 contract).
pub fn sendToAuthenticatedPeers(
    except_user_id: []const u8,
    participants: ?[]const []const u8,
    req_id: i32,
    payload: []const u8,
) void {
    // Phase 2 bus dispatch: on a logic worker with a peer capture active,
    // record the peer frames for the resp envelope instead of writing
    // sockets this process may not hold (the comet replays them).
    if (model.getPeerCapture()) |cap| {
        if (participants) |ids| {
            for (ids) |uid| {
                if (std.mem.eql(u8, uid, except_user_id)) continue;
                cap.appendPeer(uid, except_user_id, req_id, payload) catch {};
            }
        } else {
            cap.appendPeer("", except_user_id, req_id, payload) catch {};
        }
        return;
    }
    lockMutex();
    defer g_clients_mutex.unlock();
    var it = g_clients.iterator();
    while (it.next()) |entry| {
        const client_list = entry.value_ptr.*;
        for (client_list.items) |other| {
            if (!other.is_authenticated or std.mem.eql(u8, other.user_id, except_user_id)) continue;
            if (participants) |ids| {
                var in_room = false;
                for (ids) |pid| {
                    if (std.mem.eql(u8, pid, other.user_id)) {
                        in_room = true;
                        break;
                    }
                }
                if (!in_room) continue;
            }
            model.sendWSResponse(other, req_id, "", "", 0, "", payload);
        }
    }
}

/// Registry scan by connection id. Caller must hold `g_clients_mutex`.
fn findClientByConnIdLocked(conn_id: u64) ?*WSClient {
    var it = g_clients.iterator();
    while (it.next()) |entry| {
        for (entry.value_ptr.items) |c| {
            if (c.conn_id == conn_id and conn_id != 0) return c;
        }
    }
    return null;
}

/// Phase 2 bus resp path: replay one captured wire frame to the connection
/// that originated the request. Returns false when the connection is gone
/// (client disconnected while the logic node was working — the frame is
/// dropped, matching the inline path's best-effort write).
pub fn deliverRawToConn(conn_id: u64, opcode: u8, payload: []const u8) bool {
    if (!g_initialized or conn_id == 0) return false;
    lockMutex();
    defer g_clients_mutex.unlock();
    const client = findClientByConnIdLocked(conn_id) orelse return false;
    client.sendRawFrame(opcode, payload) catch return false;
    return true;
}

/// Phase 2 bus resp path: deliver one captured peer payload (e.g. an RTC
/// SignalResp) to every local connection of `user_id`.
pub fn pushBusPayloadToUser(user_id: []const u8, req_id: i32, payload: []const u8) void {
    if (!g_initialized) return;
    lockMutex();
    defer g_clients_mutex.unlock();
    if (g_clients.get(user_id)) |clients| {
        for (clients.items) |client| {
            model.sendWSResponse(client, req_id, "", "", 0, "", payload);
        }
    }
}

/// Phase 2 state patch: apply a background-status change the logic node
/// made on its virtual client to the real connection.
pub fn applyBackgroundByConnId(conn_id: u64, background: bool) bool {
    if (!g_initialized) return false;
    lockMutex();
    defer g_clients_mutex.unlock();
    const client = findClientByConnIdLocked(conn_id) orelse return false;
    client.is_background = background;
    return true;
}

pub const LogoutApplyResult = struct {
    found: bool = false,
    last_connection: bool = false,
    /// Borrowed from the (still-live) client struct; valid for the
    /// synchronous callback that follows — `markLoggedOut` only removes the
    /// registry entry, it never frees `user_id`.
    user_id: []const u8 = "",
    platform_id: i32 = 0,
};

/// Phase 2 state patch: apply a logout the logic node performed on its
/// virtual client. Must run AFTER the captured response frames were
/// delivered — removal from the registry would make the conn unfindable.
pub fn applyLogoutByConnId(conn_id: u64) LogoutApplyResult {
    if (!g_initialized) return .{};
    const client = blk: {
        lockMutex();
        defer g_clients_mutex.unlock();
        break :blk findClientByConnIdLocked(conn_id) orelse return .{};
    };
    const last = markLoggedOut(client);
    return .{ .found = true, .last_connection = last, .user_id = client.user_id, .platform_id = client.platform_id };
}

fn sendServerConfig(client: *WSClient) void {
    // The official Go/Flutter SDK's binary message switch has no case for
    // 2100 and closes the connection with 10203 "Message type not supported".
    // Only legacy JSON clients (which tolerate unknown identifiers) get it.
    if (client.is_gob_client) return;
    const allocator = core.getAllocator();
    const config = sdkws.ServerConfig{ .is_encryption = false };
    const pb_bytes = config.encode(allocator) catch return;
    defer allocator.free(pb_bytes);

    if (client.is_gob_client) {
        const resp = gob.GeneralWsResp{
            .req_identifier = model.WSServerConfigMsg,
            .err_code = 0,
            .err_msg = "",
            .msg_incr = "",
            .operation_id = "",
            .data = pb_bytes,
        };
        const encoded = gob.encodeResp(resp, allocator) catch return;
        defer allocator.free(encoded);
        client.sendBinary(encoded) catch {};
    } else {
        const encoder = std.base64.standard.Encoder;
        var b64_buf: [4096]u8 = undefined;
        const b64_data = encoder.encode(&b64_buf, pb_bytes);

        const response = std.fmt.allocPrint(allocator, "{{\"reqIdentifier\":{d},\"msgIncr\":\"\",\"operationID\":\"\",\"errCode\":0,\"errMsg\":\"\",\"data\":\"{s}\"}}", .{ model.WSServerConfigMsg, b64_data }) catch return;
        defer allocator.free(response);
        client.sendText(response) catch {};
    }
    std.log.info("[WebSocket] Sent server config to {s}", .{client.user_id});
}

// Online status subscribers
var g_online_subscribers_mutex: std.atomic.Mutex = .unlocked;
var g_online_subscribers: std.StringHashMap(std.ArrayList([]const u8)) = undefined;
var g_online_subscribers_initialized = false;

fn lockSubMutex() void {
    while (!g_online_subscribers_mutex.tryLock()) {
        std.atomic.spinLoopHint();
    }
}

pub fn handleWSSubUserOnlineStatus(client: *WSClient, req_id: i32, msg_incr: []const u8, operation_id: []const u8, data_bytes: []const u8) void {
    const req = sdkws.SubUserOnlineStatus.decode(data_bytes, core.getAllocator()) catch {
        model.sendWSError(client, req_id, msg_incr, model.WSDataError, "Failed to decode SubUserOnlineStatus", operation_id);
        return;
    };

    const allocator = core.getAllocator();
    const global = core.getGlobalAllocator();
    defer {
        for (req.subscribe_user_id) |uid| allocator.free(uid);
        allocator.free(req.subscribe_user_id);
        for (req.unsubscribe_user_id) |uid| allocator.free(uid);
        allocator.free(req.unsubscribe_user_id);
    }
    lockSubMutex();
    defer g_online_subscribers_mutex.unlock();

    if (!g_online_subscribers_initialized) {
        g_online_subscribers = std.StringHashMap(std.ArrayList([]const u8)).init(global);
        g_online_subscribers_initialized = true;
    }

    for (req.subscribe_user_id) |target_uid| {
        const entry = g_online_subscribers.getPtr(target_uid) orelse blk: {
            const key_copy = global.dupe(u8, target_uid) catch break :blk null;
            const new_list = std.ArrayList([]const u8).empty;
            g_online_subscribers.put(key_copy, new_list) catch {
                global.free(key_copy);
                break :blk null;
            };
            break :blk g_online_subscribers.getPtr(key_copy).?;
        };
        if (entry) |list| {
            var already = false;
            for (list.items) |sub| {
                if (std.mem.eql(u8, sub, client.user_id)) {
                    already = true;
                    break;
                }
            }
            if (!already) {
                const sub_copy = global.dupe(u8, client.user_id) catch continue;
                list.append(global, sub_copy) catch {
                    global.free(sub_copy);
                };
            }
        }
    }

    for (req.unsubscribe_user_id) |target_uid| {
        if (g_online_subscribers.getPtr(target_uid)) |list| {
            var i: usize = 0;
            while (i < list.items.len) {
                if (std.mem.eql(u8, list.items[i], client.user_id)) {
                    global.free(list.items[i]);
                    _ = list.orderedRemove(i);
                } else {
                    i += 1;
                }
            }
            if (list.items.len == 0) {
                if (g_online_subscribers.fetchRemove(target_uid)) |removed| {
                    global.free(removed.key);
                    var empty = removed.value;
                    empty.deinit(global);
                }
            }
        }
    }

    var elems = std.ArrayList(sdkws.SubUserOnlineStatusElem).empty;
    defer {
        for (elems.items) |e| {
            allocator.free(e.user_id);
            allocator.free(e.online_platform_ids);
        }
        elems.deinit(allocator);
    }

    for (req.subscribe_user_id) |target_uid| {
        lockMutex();
        const is_online = g_clients.contains(target_uid);
        g_clients_mutex.unlock();

        if (is_online) {
            var pids = std.ArrayList(i32).empty;
            defer pids.deinit(allocator);
            if (g_clients.get(target_uid)) |clients| {
                for (clients.items) |c| {
                    var found = false;
                    for (pids.items) |pid| {
                        if (pid == c.platform_id) {
                            found = true;
                            break;
                        }
                    }
                    if (!found) pids.append(allocator, c.platform_id) catch {};
                }
            }
            const elem = sdkws.SubUserOnlineStatusElem{
                .user_id = allocator.dupe(u8, target_uid) catch continue,
                .online_platform_ids = pids.toOwnedSlice(allocator) catch continue,
            };
            elems.append(allocator, elem) catch {};
        }
    }

    const tips = sdkws.SubUserOnlineStatusTips{
        .subscribers = elems.items,
    };
    const tips_bytes = tips.encode(allocator) catch {
        model.sendWSError(client, req_id, msg_incr, model.WSDataError, "Failed to decode SubUserOnlineStatusTips", operation_id);
        return;
    };
    defer allocator.free(tips_bytes);

    model.sendWSResponse(client, req_id, msg_incr, operation_id, 0, "", tips_bytes);
}

pub fn isUserBackground(user_id: []const u8) bool {
    // g_clients is `undefined` until module init — event subscribers (push)
    // may call this without the websocket module started.
    if (!g_initialized) return false;
    lockMutex();
    defer g_clients_mutex.unlock();
    if (g_clients.get(user_id)) |clients| {
        for (clients.items) |client| {
            if (!client.is_background) return false;
        }
        return clients.items.len > 0;
    }
    return false;
}

pub fn pushOnlineStatusChange(user_id: []const u8, online: bool, platform_id: i32) void {
    if (!g_initialized) return;
    lockSubMutex();
    defer g_online_subscribers_mutex.unlock();

    if (!g_online_subscribers_initialized) return;

    const allocator = core.getAllocator();
    if (g_online_subscribers.getPtr(user_id)) |subscribers| {
        var pids = std.ArrayList(i32).empty;
        defer pids.deinit(allocator);
        if (online) {
            pids.append(allocator, platform_id) catch {};
        }
        const elem = sdkws.SubUserOnlineStatusElem{
            .user_id = allocator.dupe(u8, user_id) catch return,
            .online_platform_ids = if (online) pids.toOwnedSlice(allocator) catch &[_]i32{} else &[_]i32{},
        };
        defer allocator.free(elem.user_id);
        defer if (online) allocator.free(elem.online_platform_ids);

        const tips = sdkws.SubUserOnlineStatusTips{
            .subscribers = &[_]sdkws.SubUserOnlineStatusElem{elem},
        };
        const tips_bytes = tips.encode(allocator) catch return;
        defer allocator.free(tips_bytes);

        for (subscribers.items) |sub_id| {
            lockMutex();
            defer g_clients_mutex.unlock();
            if (g_clients.get(sub_id)) |clients| {
                for (clients.items) |client| {
                    model.sendWSResponse(client, model.WsSubUserOnlineStatus, "", "", 0, "", tips_bytes);
                }
            }
        }
    }
}

/// Legacy JSON login (`reqFuncName: "Login"`) — token auth + registry
/// registration. Connection-layer: only auth + registry, no business.
pub fn handleLogin(client: *WSClient, params: std.json.ObjectMap) void {
    const user_id = params.get("userID") orelse {
        model.sendError(client, "Missing userID");
        return;
    };
    const token = params.get("token") orelse {
        model.sendError(client, "Missing token");
        return;
    };

    const claims = auth_mod.parseToken(token.string) catch {
        model.sendError(client, "Invalid token");
        return;
    };
    defer {
        core.getAllocator().free(claims.token);
        core.getAllocator().free(claims.user_id);
    }

    const global = core.getGlobalAllocator();
    lockMutex();
    defer g_clients_mutex.unlock();

    const user_id_copy = global.dupe(u8, user_id.string) catch {
        model.sendError(client, "Memory error");
        return;
    };
    const client_user_id = global.dupe(u8, user_id.string) catch {
        global.free(user_id_copy);
        model.sendError(client, "Memory error");
        return;
    };

    const client_list = g_clients.getPtr(user_id_copy) orelse blk: {
        const new_list: std.ArrayList(*WSClient) = .empty;
        g_clients.put(user_id_copy, new_list) catch {
            global.free(user_id_copy);
            global.free(client_user_id);
            model.sendError(client, "Memory error");
            return;
        };
        break :blk g_clients.getPtr(user_id_copy).?;
    };

    client_list.append(global, client) catch {
        global.free(user_id_copy);
        global.free(client_user_id);
        model.sendError(client, "Memory error");
        return;
    };
    core.metricWsConnectionDelta(1);

    client.user_id = client_user_id;
    client.is_authenticated = true;

    const response = std.fmt.allocPrint(core.getAllocator(), "{{\"errCode\":0,\"errMsg\":\"\",\"data\":{{\"userID\":\"{s}\"}}}}", .{claims.user_id}) catch return;
    defer core.getAllocator().free(response);
    client.sendText(response) catch {};

    std.log.info("[WebSocket] User logged in: {s}", .{claims.user_id});

    emitUserStatus(true, user_id_copy, client.platform_id);
}

// Push message to specific user if online (legacy text push)
pub fn pushToUser(user_id: []const u8, message: []const u8) void {
    if (!g_initialized) return;
    lockMutex();
    defer g_clients_mutex.unlock();

    if (g_clients.get(user_id)) |clients| {
        for (clients.items) |client| {
            client.sendText(message) catch {};
        }
        std.log.info("[WebSocket] Pushed message to user {s} ({d} clients)", .{ user_id, clients.items.len });
    }
}

pub fn pushToUsers(user_ids: []const []const u8, message: []const u8) void {
    if (!g_initialized) return;
    for (user_ids) |user_id| {
        pushToUser(user_id, message);
    }
}

pub fn broadcast(message: []const u8) void {
    if (!g_initialized) return;
    lockMutex();
    defer g_clients_mutex.unlock();

    var it = g_clients.iterator();
    while (it.next()) |entry| {
        for (entry.value_ptr.items) |client| {
            client.sendText(message) catch {};
        }
    }
}

/// Live connection count across all users (comet /metrics surface).
pub fn connectionCount() usize {
    if (!g_initialized) return 0;
    lockMutex();
    defer g_clients_mutex.unlock();
    var total: usize = 0;
    var it = g_clients.iterator();
    while (it.next()) |entry| total += entry.value_ptr.items.len;
    return total;
}

/// Cheap presence probe for cross-replica fanout: does this process hold a
/// live connection for `user_id`?
pub fn hasLocalClient(user_id: []const u8) bool {
    // Cross-replica fanout probes this from event subscribers that can run
    // before the websocket module started (and in tests that never start it).
    if (!g_initialized) return false;
    lockMutex();
    defer g_clients_mutex.unlock();
    if (g_clients.get(user_id)) |list| return list.items.len > 0;
    return false;
}

pub fn pushMsgProtobuf(user_id: []const u8, conversation_id: []const u8, msg_data: sdkws.MsgData) void {
    const allocator = core.getAllocator();

    const pull_msgs = sdkws.PullMsgs{
        .msgs = &[_]sdkws.MsgData{msg_data},
        .is_end = true,
        .end_seq = msg_data.seq,
    };

    // Upstream shape: msgs is map<string, PullMsgs> keyed by conversation ID.
    const entries = [_]sdkws.PushMsgsEntry{.{ .conversation_id = conversation_id, .pull = pull_msgs }};
    const push_msgs = sdkws.PushMessages{
        .msgs = &entries,
        .notification_msgs = &.{},
    };

    const pb_bytes = push_msgs.encode(allocator) catch |e| {
        std.log.err("[WebSocket] Failed to encode PushMsg protobuf: {s}", .{@errorName(e)});
        return;
    };
    defer allocator.free(pb_bytes);

    pushMsgProtobufBytes(user_id, pb_bytes, msg_data.seq);
}

fn pushMsgProtobufBytes(user_id: []const u8, pb_bytes: []const u8, seq: i64) void {
    _ = seq;
    // Same pre-init hazard as `pushToUser`: message events are emitted while
    // the websocket module may still be starting (or absent in tests).
    if (!g_initialized) return;
    lockMutex();
    defer g_clients_mutex.unlock();

    if (g_clients.get(user_id)) |clients| {
        for (clients.items) |client| {
            model.sendWSResponse(client, model.WSPushMsg, "", "", 0, "", pb_bytes);
        }
        std.log.info("[WebSocket] Pushed protobuf message to user {s} ({d} clients)", .{ user_id, clients.items.len });
    }
}

/// Push an OpenIM system notification (1201-1599 / 2101): the official SDK
/// reads `notificationMsgs`, not `msgs`, and routes it to the tip handlers.
pub fn pushNotificationProtobuf(user_id: []const u8, conversation_id: []const u8, msg_data: sdkws.MsgData) void {
    const allocator = core.getAllocator();
    const pull_msgs = sdkws.PullMsgs{
        .msgs = &[_]sdkws.MsgData{msg_data},
        .is_end = true,
        .end_seq = msg_data.seq,
    };
    const entries = [_]sdkws.PushMsgsEntry{.{ .conversation_id = conversation_id, .pull = pull_msgs }};
    const push_msgs = sdkws.PushMessages{ .msgs = &.{}, .notification_msgs = &entries };
    const pb_bytes = push_msgs.encode(allocator) catch |e| {
        std.log.err("[WebSocket] Failed to encode notification protobuf: {s}", .{@errorName(e)});
        return;
    };
    defer allocator.free(pb_bytes);
    pushMsgProtobufBytes(user_id, pb_bytes, msg_data.seq);
}

pub fn pushMsgProtobufToUsers(user_ids: []const []const u8, conversation_id: []const u8, msg_data: sdkws.MsgData) void {
    for (user_ids) |user_id| {
        pushMsgProtobuf(user_id, conversation_id, msg_data);
    }
}

/// Server-originated RTC signal (1004) — used by the SFU webhook bridge to
/// announce participant/room state changes to the remaining room members.
/// Encodes one `SignalResp` and pushes it to every connection of each user.
pub fn pushSignalToUsers(user_ids: []const []const u8, room_id: []const u8, signal_type: i32, from_user_id: []const u8, data: []const u8) void {
    if (!g_initialized or user_ids.len == 0) return;
    const allocator = core.getAllocator();
    const resp = sdkws.SignalResp{
        .room_id = room_id,
        .signal_type = signal_type,
        .user_id = from_user_id,
        .data = data,
    };
    const pb_bytes = resp.encode(allocator) catch |e| {
        std.log.err("[WebSocket] Failed to encode SignalResp protobuf: {s}", .{@errorName(e)});
        return;
    };
    defer allocator.free(pb_bytes);

    lockMutex();
    defer g_clients_mutex.unlock();
    for (user_ids) |user_id| {
        if (g_clients.get(user_id)) |clients| {
            for (clients.items) |client| {
                model.sendWSResponse(client, model.WSSendSignalMsg, "", "", 0, "", pb_bytes);
            }
        }
    }
}

pub fn kickUser(user_id: []const u8, reason: []const u8) void {
    // Admin block runs before the websocket module starts in some tests (and a
    // startup error leaves it unstarted); `g_clients` is undefined until init.
    if (!g_initialized) return;
    lockMutex();
    defer g_clients_mutex.unlock();

    if (g_clients.get(user_id)) |clients| {
        for (clients.items) |client| {
            model.sendWSResponse(client, model.WSKickOnlineMsg, "", "", 0, reason, &[_]u8{});
            if (client.framer) |f| {
                const fr: *zmodu.im.WsFramer = @ptrCast(@alignCast(f));
                fr.writeClose() catch {};
            }
        }
        std.log.info("[WebSocket] Kicked user {s} ({d} clients)", .{ user_id, clients.items.len });
    }
}

/// `{type:ping}` detection — connection-layer (heartbeat must always be
/// answered without touching business dispatch).
pub fn isTextPing(payload: []const u8) bool {
    if (payload.len < 15) return false;
    const ping_pat = "{\"type\":\"ping\"}";
    return std.mem.eql(u8, payload[0..ping_pat.len], ping_pat);
}
