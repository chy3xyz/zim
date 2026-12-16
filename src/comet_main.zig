//! zim-comet — standalone connection layer (Phase 3 of the split, see
//! docs/architecture-split.md).
//!
//! This binary terminates WebSocket connections and nothing else:
//! handshake auth, frame codec, client registry and push replay live in
//! `modules/websocket/ws_conn.zig`; client frames are published to the
//! logic node over the zmodu cluster bus (`zim_req`) and answered via
//! `zim_resp_<node>` (modules/ws_bus.zig). Presence transitions are
//! reported to the logic node (`zim_presence`) — the comet never writes
//! business tables.
//!
//! Deliberately NOT initialized here: gateway/routing, message/group/
//! friend services, crontask, push workers. The only database access is
//! the read-only token lookup in handshake auth (`auth_tokens` rows are
//! opaque tokens — validation is a DB read by construction), via the
//! legacy db_postgres pool; the zent pool is not started.
//!
//! Config: the usual config.yaml sections. Required:
//!   [gateway] ws_port (listen), ws_dispatch="bus",
//!             ws_logic_node="<logic node id>"
//!   [cluster] fanout="zmodu", node_id, port, peers, secret
//!   [jwt]     secret (must match the logic node's signer)
//!   [database] (token reads)
//!
//! Lifecycle: SIGINT/SIGTERM use the default terminate action — the
//! comet is stateless, so an abrupt exit loses only in-flight frames
//! (clients resync via GetMaxSeq/pull, the bus contract).

const std = @import("std");
const core = @import("core");
const config_mod = @import("modules/config.zig");
const db_mod = @import("modules/db_postgres.zig");
const auth_mod = @import("modules/auth.zig");
const fanout = @import("modules/ws_fanout_zmodu.zig");
const ws_bus = @import("modules/ws_bus.zig");
const conn = @import("modules/websocket/ws_conn.zig");
const model = @import("modules/websocket/model.zig");
const gob = @import("modules/gob.zig");

const WSClient = conn.WSClient;

fn presenceHook(online: bool, user_id: []const u8, platform_id: i32) void {
    ws_bus.publishPresence(user_id, online, platform_id);
}

pub fn main(init: std.process.Init) !void {
    const allocator = init.gpa;
    const io = init.io;

    try core.init(allocator, io);
    defer core.deinit();

    // ${ENV}/ZIM_CONFIG expansion must be live before the config module
    // reads the file (same contract as the logic binary's main).
    config_mod.setEnviron(init.environ_map);
    try config_mod.init();
    defer config_mod.deinit();
    const cfg = config_mod.getConfig();

    if (!std.mem.eql(u8, cfg.cluster.fanout, "zmodu")) {
        core.logJson(.{
            .event = "zim_comet_bad_config",
            .level = "error",
            .detail = "[cluster] fanout must be \"zmodu\" for zim-comet",
        });
        return error.CometRequiresZmoduFanout;
    }
    if (cfg.gateway.ws_logic_node.len == 0) {
        core.logJson(.{
            .event = "zim_comet_bad_config",
            .level = "error",
            .detail = "[gateway] ws_logic_node must name the logic node for zim-comet",
        });
        return error.CometRequiresLogicNode;
    }

    // Token-read infrastructure only (handshake auth). No business
    // service is initialized beyond this.
    try db_mod.init();
    defer db_mod.deinit();
    try auth_mod.init();
    defer auth_mod.deinit();

    // Cluster bus: registers the ws_bus transport (publish/subscribe/
    // node-id) and subscribes the fanout push topic — comet replays
    // cross-node pushes to its local sockets via that path.
    try fanout.init(allocator, cfg);
    defer fanout.deinit();

    try conn.init();
    defer conn.deinit();
    conn.setIo(io);

    // Comet role inside ws_bus: no logic workers, no zim_req handling —
    // requests are published to ws_logic_node, responses replayed here.
    try ws_bus.init();
    defer ws_bus.deinit();

    conn.setPresenceHook(&presenceHook);
    conn.setClientMessageHandler(&cometFrameHandler);

    try conn.startServer(io, allocator, cfg.gateway.ws_port);

    core.logJson(.{
        .event = "zim_comet_ready",
        .node = fanout.nodeId(),
        .logic_node = cfg.gateway.ws_logic_node,
        .ws_port = cfg.gateway.ws_port,
    });

    // Stateless until killed (see header). 1 s cadence keeps shutdown
    // latency irrelevant for a process whose only state is sockets.
    while (true) {
        std.Io.sleep(io, .{ .nanoseconds = 1_000_000_000 }, .real) catch break;
    }
}

// ── comet frame handler ──────────────────────────────────────────────────
//
// Mirrors websocket/root.zig's envelope handling for the frames a comet
// can serve without business code: reqIdentifier frames (text JSON and
// binary GOB) are published to the logic node; the legacy text `Login`
// stays connection-local (it only authenticates + registers); 2005
// online-status queries are answered from the local registry. Legacy
// reqFuncName business frames (SendMsg/PullMsgBySeq/SyncMsg) have no
// comet-side implementation and are rejected explicitly.

fn cometFrameHandler(client: *WSClient, payload: []const u8, kind: conn.MessageKind) void {
    switch (kind) {
        .text => cometTextFrame(client, payload),
        .binary => cometBinaryFrame(client, payload),
    }
}

fn cometTextFrame(client: *WSClient, message: []const u8) void {
    const parsed = std.json.parseFromSlice(std.json.Value, core.getAllocator(), message, .{}) catch {
        model.sendError(client, "Invalid JSON");
        return;
    };
    defer parsed.deinit();

    if (parsed.value != .object) {
        model.sendError(client, "Invalid JSON");
        return;
    }
    const obj = parsed.value.object;

    const func_name = if (obj.get("reqFuncName")) |f| (if (f == .string) f.string else "") else "";
    if (std.mem.eql(u8, func_name, "Login")) {
        conn.handleLogin(client, obj);
        return;
    }
    if (!client.is_authenticated) {
        model.sendError(client, "Unauthorized");
        return;
    }

    const req_id_val = obj.get("reqIdentifier") orelse {
        if (func_name.len > 0) {
            model.sendError(client, "Legacy frames are not supported by zim-comet (reqIdentifier protocol required)");
        } else {
            model.sendError(client, "Missing reqFuncName or reqIdentifier");
        }
        return;
    };
    const req_id: i32 = switch (req_id_val) {
        .integer => |v| @as(i32, @intCast(v)),
        .float => |v| @as(i32, @intFromFloat(v)),
        else => {
            model.sendWSError(client, 0, "", model.WSDataError, "Invalid reqIdentifier", null);
            return;
        },
    };
    const msg_incr = stringField(obj, "msgIncr");
    const operation_id = stringField(obj, "operationID");
    const data_b64 = stringField(obj, "data");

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

    if (req_id == model.WsSubUserOnlineStatus) {
        conn.handleWSSubUserOnlineStatus(client, req_id, msg_incr, operation_id, data_bytes);
        return;
    }
    if (!ws_bus.publishRequest(client, req_id, msg_incr, operation_id, data_bytes)) {
        model.sendWSError(client, req_id, msg_incr, model.WSDataError, "Logic unavailable", operation_id);
    }
}

fn cometBinaryFrame(client: *WSClient, message: []const u8) void {
    const req = gob.decodeReq(message, core.getAllocator()) catch |e| {
        std.log.err("[zim-comet] Failed to decode GOB request: {s}", .{@errorName(e)});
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

    if (req.req_identifier == model.WsSubUserOnlineStatus) {
        conn.handleWSSubUserOnlineStatus(client, req.req_identifier, req.msg_incr, req.operation_id, req.data);
        return;
    }
    if (!ws_bus.publishRequest(client, req.req_identifier, req.msg_incr, req.operation_id, req.data)) {
        const resp = gob.GeneralWsResp{
            .req_identifier = req.req_identifier,
            .err_code = model.WSDataError,
            .err_msg = "Logic unavailable",
            .msg_incr = req.msg_incr,
            .operation_id = req.operation_id,
            .data = &[_]u8{},
        };
        const encoded = gob.encodeResp(resp, core.getAllocator()) catch return;
        defer core.getAllocator().free(encoded);
        client.sendBinary(encoded) catch {};
    }
}

fn stringField(obj: std.json.ObjectMap, name: []const u8) []const u8 {
    const v = obj.get(name) orelse return "";
    return if (v == .string) v.string else "";
}
