const std = @import("std");
const zmodu = @import("zmodu");
const core = @import("core");
const config_mod = @import("../config.zig");
const auth_mod = @import("../auth.zig");
const user_mod = @import("../user.zig");
const event_bus_mod = @import("../event_bus.zig");
const sdkws = @import("sdkws");
const gob = @import("../gob.zig");
const gzip_codec = @import("gzip.zig");
const model = @import("model.zig");
const service = @import("service.zig");

const WSClient = model.WSClient;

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

pub const info: zmodu.api.Module = .{
    .name = "websocket",
    .description = "WebSocket server for real-time IM communication",
    .dependencies = &.{ "config", "auth", "event_bus" },
    .runtime = .{
        .worker_count = 4,
        .max_concurrent = 1000,
    },
};

// Global Io instance
var g_io: std.Io = undefined;
var g_io_set = false;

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
    g_io_set = true;
    model.setIo(io);
}

fn lockMutex() void {
    while (!g_clients_mutex.tryLock()) {
        std.atomic.spinLoopHint();
    }
}

/// Emit user online/offline with the JSON payload shape the async handlers
/// in main.zig expect (`{"user_id":"...","online":true|false}`).
fn emitUserStatus(online: bool, user_id: []const u8) void {
    const payload = std.fmt.allocPrint(core.getAllocator(), "{{\"user_id\":\"{s}\",\"online\":{s}}}", .{ user_id, if (online) "true" else "false" }) catch return;
    defer core.getAllocator().free(payload);
    const eb = event_bus_mod.getEventBus();
    if (online) {
        eb.emit(.user_online, "websocket", payload);
    } else {
        eb.emit(.user_offline, "websocket", payload);
    }
}

pub fn init() !void {
    g_clients = std.StringHashMap(std.ArrayList(*WSClient)).init(core.getAllocator());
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

    lockMutex();
    defer g_clients_mutex.unlock();

    var it = g_clients.iterator();
    while (it.next()) |entry| {
        entry.value_ptr.deinit(core.getAllocator());
    }
    g_clients.deinit();
    g_initialized = false;
    std.log.info("WebSocketModule deinitialized", .{});
}

// ============================================================
// zmodu http.Server + ws_routes transport (replaces the custom
// hand-rolled WebSocket server). The protocol layer below
// (handleClientMessage / handleClientMessageBinary and friends)
// is unchanged; only frame transport is delegated to zmodu.
// ============================================================

var g_ws_server: ?zmodu.http.Server = null;
var g_ws_thread: ?std.Thread = null;
/// Shared 4 KiB WS read-buffer pool; must outlive `g_ws_server` (the server
/// holds a pointer). Initialized before `runInBackground`, freed after `deinit`.
var g_ws_buffer_pool: ?zmodu.im.BufferPool = null;

pub fn startServer(io: std.Io, allocator: std.mem.Allocator, port: u16) !void {
    const cfg = @import("../config.zig").getConfig().gateway;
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

/// Creates a heap-allocated WSClient (destroyed in onClose) and registers it
/// in the global client registry. Returns the client as the session pointer.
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
    const handshake = parseHandshake(core.getAllocator(), ctx) orelse {
        std.log.warn("[WebSocket] handshake missing credentials (v/sendID/userID + token)", .{});
        return null;
    };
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

    const client = core.getAllocator().create(WSClient) catch return null;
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

    // The registry key and the client's own copy must be separate allocations:
    // onClose frees `client.user_id`, and the map key must outlive the socket.
    const user_id_copy = core.getAllocator().dupe(u8, send_id) catch {
        core.getAllocator().destroy(client);
        return null;
    };
    const client_user_id = core.getAllocator().dupe(u8, send_id) catch {
        core.getAllocator().free(user_id_copy);
        core.getAllocator().destroy(client);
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
            core.getAllocator().free(user_id_copy);
            core.getAllocator().free(client_user_id);
            core.getAllocator().destroy(client);
            return null;
        };
        break :blk g_clients.getPtr(user_id_copy).?;
    };

    client_list.append(core.getAllocator(), client) catch {
        core.getAllocator().free(user_id_copy);
        core.getAllocator().free(client_user_id);
        core.getAllocator().destroy(client);
        return null;
    };
    core.metricWsConnectionDelta(1);

    client.user_id = client_user_id;
    client.is_authenticated = true;
    std.log.info("[WebSocket] User auto-authenticated via handshake token: {s} platform: {d}", .{ send_id, platform_id });

    sendServerConfig(client);

    emitUserStatus(true, user_id_copy);
    return client;
}

fn onMessage(session: ?*anyopaque, msg: []const u8, kind: zmodu.im.WsFrameKind) void {
    const client: *WSClient = @ptrCast(@alignCast(session orelse return));
    std.log.info("[WSDBG] onMessage kind={s} len={d} user={s}", .{ @tagName(kind), msg.len, client.user_id });
    switch (kind) {
        .text => {
            if (service.isTextPing(msg)) {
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
                handleClientMessage(client, msg);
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
            handleClientMessageBinary(client, payload);
        },
    }
}

fn onClose(session: ?*anyopaque) void {
    const client: *WSClient = @ptrCast(@alignCast(session orelse return));
    var last_connection = false;
    if (client.is_authenticated and client.user_id.len > 0) {
        {
            lockMutex();
            defer g_clients_mutex.unlock();
            if (g_clients.getPtr(client.user_id)) |clients| {
                for (clients.items, 0..) |c, i| {
                    if (c == client) {
                        _ = clients.orderedRemove(i);
                        core.metricWsConnectionDelta(-1);
                        break;
                    }
                }
                last_connection = clients.items.len == 0;
            }
        }
        if (last_connection) {
            // Persist offline + emit status only after the registry lock is
            // released (setOnline fans out through the event bus).
            user_mod.setOnline(client.user_id, false);
            // Drop the empty entry so the map does not accumulate keys (and
            // so a reconnect cannot collide with a stale key).
            lockMutex();
            if (g_clients.fetchRemove(client.user_id)) |kv| {
                core.getAllocator().free(kv.key);
                var empty = kv.value;
                empty.deinit(core.getAllocator());
            }
            g_clients_mutex.unlock();
        }
        client.is_authenticated = false;
    }
    std.log.info("[WebSocket] Client disconnected", .{});
    if (client.user_id.len > 0) core.getAllocator().free(client.user_id);
    core.getAllocator().destroy(client);
}

fn handleClientMessage(client: *WSClient, message: []const u8) void {
    std.log.info("[WebSocket] Received text message: {s}", .{message});

    const parsed = std.json.parseFromSlice(std.json.Value, core.getAllocator(), message, .{}) catch {
        model.sendError(client, "Invalid JSON");
        return;
    };
    defer parsed.deinit();

    const root_val = parsed.value;
    const is_login = if (root_val.object.get("reqFuncName")) |name| std.mem.eql(u8, name.string, "Login") else false;
    if (!client.is_authenticated and !is_login) {
        model.sendError(client, "Unauthorized");
        return;
    }

    if (root_val.object.get("reqIdentifier")) |req_id_val| {
        const req_id = switch (req_id_val) {
            .integer => |v| @as(i32, @intCast(v)),
            .float => |v| @as(i32, @intFromFloat(v)),
            else => {
                model.sendWSError(client, 0, "", model.WSDataError, "Invalid reqIdentifier", null);
                return;
            },
        };
        const token = if (root_val.object.get("token")) |t| t.string else "";
        const send_id = if (root_val.object.get("sendID")) |s| s.string else "";
        const operation_id = if (root_val.object.get("operationID")) |op| op.string else "";
        const msg_incr = if (root_val.object.get("msgIncr")) |mi| mi.string else "";

        handleReqMessage(client, req_id, token, send_id, operation_id, msg_incr, root_val.object);
        return;
    }

    if (root_val.object.get("reqFuncName")) |func_name| {
        const name = func_name.string;
        if (std.mem.eql(u8, name, "Login")) {
            handleLogin(client, root_val.object);
        } else if (std.mem.eql(u8, name, "SendMsg")) {
            service.handleSendMsg(client, root_val.object);
        } else if (std.mem.eql(u8, name, "PullMsgBySeq")) {
            service.handlePullMsg(client, root_val.object);
        } else if (std.mem.eql(u8, name, "SyncMsg")) {
            service.handleSyncMsg(client, root_val.object);
        } else {
            model.sendError(client, "Unknown function name");
        }
    } else {
        model.sendError(client, "Missing reqFuncName or reqIdentifier");
    }
}

fn handleClientMessageBinary(client: *WSClient, message: []const u8) void {
    std.log.info("[WebSocket] Received binary message ({d} bytes)", .{message.len});

    const req = gob.decodeReq(message, core.getAllocator()) catch |e| {
        std.log.err("[WebSocket] Failed to decode GOB request: {s}", .{@errorName(e)});
        const resp = gob.GeneralWsResp{
            .req_identifier = 0,
            .err_code = model.WSDataError,
            .err_msg = "Invalid GOB request",
            .msg_incr = "",
            .operation_id = "",
            .data = &[_]u8{},
        };
        const encoded = gob.encodeResp(resp, core.getAllocator()) catch return;
        defer core.getAllocator().free(encoded);
        client.sendBinary(encoded) catch {};
        return;
    };
    // GOB string fields borrow the input frame; only `data` is owned.
    defer gob.freeReq(req, core.getAllocator());

    std.log.info("[WebSocket] GOB req identifier={d} send_id={s} operation_id={s}", .{ req.req_identifier, req.send_id, req.operation_id });
    handleReqMessageDirect(client, req.req_identifier, req.token, req.send_id, req.operation_id, req.msg_incr, req.data);
}

fn handleReqMessage(client: *WSClient, req_id: i32, token: []const u8, send_id: []const u8, operation_id: []const u8, msg_incr: []const u8, params: std.json.ObjectMap) void {
    const data_b64 = if (params.get("data")) |d| d.string else "";
    var data_buf: [65536]u8 = undefined;
    const data_bytes = blk: {
        if (data_b64.len == 0) break :blk &[_]u8{};
        const decoder = std.base64.standard.Decoder;
        const decoded_len = decoder.calcSizeForSlice(data_b64) catch {
            model.sendWSError(client, req_id, msg_incr, model.WSDataError, "Invalid base64 data", operation_id);
            return;
        };
        if (decoded_len > data_buf.len) {
            model.sendWSError(client, req_id, msg_incr, model.WSDataError, "Data too large", operation_id);
            return;
        }
        decoder.decode(data_buf[0..decoded_len], data_b64) catch {
            model.sendWSError(client, req_id, msg_incr, model.WSDataError, "Invalid base64 data", operation_id);
            return;
        };
        break :blk data_buf[0..decoded_len];
    };

    handleReqMessageDirect(client, req_id, token, send_id, operation_id, msg_incr, data_bytes);
}

fn handleReqMessageDirect(client: *WSClient, req_id: i32, token: []const u8, send_id: []const u8, operation_id: []const u8, msg_incr: []const u8, data_bytes: []const u8) void {
    _ = token;
    _ = send_id;

    switch (req_id) {
        model.WSGetNewestSeq => service.handleWSGetMaxSeq(client, req_id, msg_incr, operation_id, data_bytes),
        model.WSPullMsgBySeqList => service.handleWSPullMsgBySeqList(client, req_id, msg_incr, operation_id, data_bytes),
        model.WSSendMsg => service.handleWSSendMsg(client, req_id, msg_incr, operation_id, data_bytes),
        model.WSSendSignalMsg => handleWSSendSignalMsg(client, req_id, msg_incr, operation_id, data_bytes),
        model.WSPullMsg => service.handleWSPullMsg(client, req_id, msg_incr, operation_id, data_bytes),
        model.WSGetConvMaxReadSeq => service.handleWSGetConvMaxReadSeq(client, req_id, msg_incr, operation_id, data_bytes),
        model.WsPullConvLastMessage => service.handleWSPullConvLastMessage(client, req_id, msg_incr, operation_id, data_bytes),
        model.WsLogoutMsg => handleWSLogout(client, req_id, msg_incr, operation_id, data_bytes),
        model.WsSetBackgroundStatus => service.handleWSSetBackgroundStatus(client, req_id, msg_incr, operation_id, data_bytes),
        model.WsSubUserOnlineStatus => handleWSSubUserOnlineStatus(client, req_id, msg_incr, operation_id, data_bytes),
        else => model.sendWSError(client, req_id, msg_incr, model.WSDataError, "Unknown reqIdentifier", operation_id),
    }
}

fn handleWSSendSignalMsg(client: *WSClient, req_id: i32, msg_incr: []const u8, operation_id: []const u8, data_bytes: []const u8) void {
    const signal_req = sdkws.SignalReq.decode(data_bytes, core.getAllocator()) catch {
        model.sendWSError(client, req_id, msg_incr, model.WSDataError, "Failed to decode SignalReq", operation_id);
        return;
    };
    defer {
        core.getAllocator().free(signal_req.room_id);
        core.getAllocator().free(signal_req.user_id);
        core.getAllocator().free(signal_req.data);
    }

    core.logJson(.{ .event = "ws_signal", .room = signal_req.room_id, .user = signal_req.user_id, .signal_type = signal_req.signal_type });

    const resp = sdkws.SignalResp{
        .room_id = signal_req.room_id,
        .signal_type = signal_req.signal_type,
        .user_id = signal_req.user_id,
        .data = signal_req.data,
    };
    const resp_bytes = resp.encode(core.getAllocator()) catch {
        model.sendWSError(client, req_id, msg_incr, model.WSDataError, "Failed to encode SignalResp", operation_id);
        return;
    };
    defer core.getAllocator().free(resp_bytes);

    // Phase 88: deliver signaling to the room's participants only (was:
    // broadcast to every authenticated client — a privacy/traffic leak for
    // anyone not in the room). Unknown room falls back to the legacy
    // broadcast so out-of-band signals keep flowing.
    const participants: ?[]const []const u8 = blk: {
        const ids = @import("../gateway/rtc_persistence.zig").getParticipantIds(signal_req.room_id) catch |err| {
            core.logJson(.{ .event = "ws_signal_participants", .err = @errorName(err) });
            break :blk null;
        };
        core.logJson(.{ .event = "ws_signal_participants", .count = ids.len });
        if (ids.len == 0) break :blk null;
        break :blk ids;
    };

    lockMutex();
    defer g_clients_mutex.unlock();
    var it = g_clients.iterator();
    while (it.next()) |entry| {
        const client_list = entry.value_ptr.*;
        for (client_list.items) |other| {
            if (!other.is_authenticated or std.mem.eql(u8, other.user_id, client.user_id)) continue;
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
            model.sendWSResponse(other, req_id, "", "", 0, "", resp_bytes);
        }
    }

    // Echo the signal back to the sender so clients can confirm delivery.
    model.sendWSResponse(client, req_id, msg_incr, operation_id, 0, "", resp_bytes);
}

fn handleWSLogout(client: *WSClient, req_id: i32, msg_incr: []const u8, operation_id: []const u8, data_bytes: []const u8) void {
    _ = data_bytes;

    var last_connection = false;
    if (client.is_authenticated and client.user_id.len > 0) {
        {
            lockMutex();
            defer g_clients_mutex.unlock();
            if (g_clients.getPtr(client.user_id)) |clients| {
                for (clients.items, 0..) |c, i| {
                    if (c == client) {
                        _ = clients.orderedRemove(i);
                        core.metricWsConnectionDelta(-1);
                        break;
                    }
                }
                last_connection = clients.items.len == 0;
            }
        }
        if (last_connection) user_mod.setOnline(client.user_id, false);
        client.is_authenticated = false;
    }

    model.sendWSResponse(client, req_id, msg_incr, operation_id, 0, "", &[_]u8{});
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

fn handleWSSubUserOnlineStatus(client: *WSClient, req_id: i32, msg_incr: []const u8, operation_id: []const u8, data_bytes: []const u8) void {
    const req = sdkws.SubUserOnlineStatus.decode(data_bytes, core.getAllocator()) catch {
        model.sendWSError(client, req_id, msg_incr, model.WSDataError, "Failed to decode SubUserOnlineStatus", operation_id);
        return;
    };

    const allocator = core.getAllocator();
    lockSubMutex();
    defer g_online_subscribers_mutex.unlock();

    if (!g_online_subscribers_initialized) {
        g_online_subscribers = std.StringHashMap(std.ArrayList([]const u8)).init(allocator);
        g_online_subscribers_initialized = true;
    }

    for (req.subscribe_user_id) |target_uid| {
        const entry = g_online_subscribers.getPtr(target_uid) orelse blk: {
            const new_list = std.ArrayList([]const u8).empty;
            g_online_subscribers.put(target_uid, new_list) catch break :blk null;
            break :blk g_online_subscribers.getPtr(target_uid).?;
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
                list.append(allocator, allocator.dupe(u8, client.user_id) catch continue) catch {};
            }
        }
    }

    for (req.unsubscribe_user_id) |target_uid| {
        if (g_online_subscribers.getPtr(target_uid)) |list| {
            var i: usize = 0;
            while (i < list.items.len) {
                if (std.mem.eql(u8, list.items[i], client.user_id)) {
                    allocator.free(list.items[i]);
                    _ = list.orderedRemove(i);
                } else {
                    i += 1;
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
        model.sendWSError(client, req_id, msg_incr, model.WSDataError, "Failed to encode SubUserOnlineStatusTips", operation_id);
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

fn handleLogin(client: *WSClient, params: std.json.ObjectMap) void {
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

    lockMutex();
    defer g_clients_mutex.unlock();

    const user_id_copy = core.getAllocator().dupe(u8, user_id.string) catch {
        model.sendError(client, "Memory error");
        return;
    };
    const client_user_id = core.getAllocator().dupe(u8, user_id.string) catch {
        core.getAllocator().free(user_id_copy);
        model.sendError(client, "Memory error");
        return;
    };

    const client_list = g_clients.getPtr(user_id_copy) orelse blk: {
        const new_list: std.ArrayList(*WSClient) = .empty;
        g_clients.put(user_id_copy, new_list) catch {
            core.getAllocator().free(user_id_copy);
            core.getAllocator().free(client_user_id);
            model.sendError(client, "Memory error");
            return;
        };
        break :blk g_clients.getPtr(user_id_copy).?;
    };

    client_list.append(core.getAllocator(), client) catch {
        core.getAllocator().free(user_id_copy);
        core.getAllocator().free(client_user_id);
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

    emitUserStatus(true, user_id_copy);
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
