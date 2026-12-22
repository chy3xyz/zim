//! WebSocket module — **business orchestrator**.
//!
//! Phase 1 of the connection/business split (goim-style): the pure transport
//! (server lifecycle, handshake auth, frame codec, client registry, push
//! delivery) lives in `ws_conn.zig` and imports **no business modules**.
//! This file registers the business frame handler (`service.zig` dispatch:
//! GetMaxSeq / SendMsg / PullMsg / Signal / Logout / …) and re-exports the
//! connection-layer API so gateway/push/fanout callers keep importing
//! `websocket.zig` unchanged.
//!
//! Phase 2 (ws_dispatch="bus", see docs/architecture-split.md): frames
//! travel over the zmodu bus (zim_req -> logic worker -> zim_resp_<node>)
//! and this switch runs against a virtual capture client on the logic node.

const std = @import("std");
const core = @import("core");
const sdkws = @import("sdkws");
const gob = @import("../gob.zig");
const model = @import("protocol/model.zig");
const service = @import("protocol/service.zig");
const conn = @import("transport/ws_conn.zig");
const user_mod = @import("../user/api.zig");
const ws_bus = @import("transport/ws_bus.zig");

const WSClient = conn.WSClient;

/// Signal scoping provider (Phase 88): wired by main to the RTC persistence
/// lookup so websocket never imports the gateway module (dependency-cycle
/// free). Null falls back to the legacy authenticated-peer broadcast.
pub const ParticipantIdsFn = *const fn ([]const u8) anyerror![]const []const u8;
var g_participant_ids_fn: ?ParticipantIdsFn = null;

pub fn setSignalParticipantsProvider(provider: ?ParticipantIdsFn) void {
    g_participant_ids_fn = provider;
}

// ---- connection-layer re-exports (public API preserved) ----

pub const WSClientAlias = WSClient;
pub const platformClass = conn.platformClass;
pub const shouldKickOld = conn.shouldKickOld;
pub const allowHandshake = conn.allowHandshake;
pub const isTextPing = conn.isTextPing;
pub const isUserBackground = conn.isUserBackground;
pub const pushOnlineStatusChange = conn.pushOnlineStatusChange;
pub const pushToUser = conn.pushToUser;
pub const pushToUsers = conn.pushToUsers;
pub const broadcast = conn.broadcast;
pub const hasLocalClient = conn.hasLocalClient;
pub const pushMsgProtobuf = conn.pushMsgProtobuf;
pub const pushNotificationProtobuf = conn.pushNotificationProtobuf;
pub const pushMsgProtobufToUsers = conn.pushMsgProtobufToUsers;
pub const pushSignalToUsers = conn.pushSignalToUsers;
pub const kickUser = conn.kickUser;
pub const handleLogin = conn.handleLogin;
pub const handleWSSubUserOnlineStatus = conn.handleWSSubUserOnlineStatus;
pub const sendToAuthenticatedPeers = conn.sendToAuthenticatedPeers;
pub const markLoggedOut = conn.markLoggedOut;

pub fn init() !void {
    try conn.init();
    conn.setClientMessageHandler(&handleClientMessageDispatch);
    // Phase 2 bus dispatch: this file's reqIdentifier switch is the logic
    // handler the ws_bus workers invoke against virtual clients.
    ws_bus.setLogicHandler(&logicDispatchAdapter);
    ws_bus.setLogoutHandler(&onBusRemoteLogout);
    ws_bus.setPresenceHandler(&onBusPresence);
}

fn onBusRemoteLogout(user_id: []const u8) void {
    user_mod.setOnline(user_id, false);
}

/// Phase 3: a peer comet reported a connection transition over the bus.
/// Same effects as the embedded path (`user.setOnline` emits the core
/// user_online/offline event; `pushOnlineStatusChange` fans out to
/// local subscribers).
fn onBusPresence(user_id: []const u8, online: bool, platform_id: i32) void {
    user_mod.setOnline(user_id, online);
    conn.pushOnlineStatusChange(user_id, online, platform_id);
}

/// ws_bus LogicHandler shape (client, reqId, msgIncr, operationID, data)
/// adapted to the internal 7-arg dispatch (token/sendID are unused there —
/// the connection identity already traveled in the bus envelope).
fn logicDispatchAdapter(client: *WSClient, req_id: i32, msg_incr: []const u8, operation_id: []const u8, data_bytes: []const u8) void {
    handleReqMessageDirect(client, req_id, "", "", operation_id, msg_incr, data_bytes);
}

pub fn deinit() void {
    ws_bus.deinit();
    conn.deinit();
}

/// Start Phase 2 bus dispatch. Must run after ws_fanout has registered the
/// cluster-bus transport (main.zig calls this after `app.start()`); stays
/// a logged no-op in inline/postgres configurations.
pub fn initBusDispatch() !void {
    try ws_bus.init();
}

pub fn deinitBusDispatch() void {
    ws_bus.deinit();
}

pub fn setIo(io: std.Io) void {
    conn.setIo(io);
}

pub fn startServer(io: std.Io, allocator: std.mem.Allocator, port: u16) !void {
    try conn.startServer(io, allocator, port);
}

/// Frame-kind router: text frames are legacy JSON, binary frames are the
/// official GOB transport. The connection layer has already done the
/// handshake auth, ping/pong and gzip decompression by the time we get here.
fn handleClientMessageDispatch(client: *WSClient, payload: []const u8, kind: conn.MessageKind) void {
    switch (kind) {
        .text => handleClientMessage(client, payload),
        .binary => handleClientMessageBinary(client, payload),
    }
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
            conn.handleLogin(client, root_val.object);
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

    // Phase 2 bus dispatch (docs/architecture-split.md): publish the frame
    // to the logic node and let its worker run this same switch against a
    // virtual client; captured frames return over `zim_resp_<origin>`.
    // Excluded here:
    //   * virtual clients (capture != null) — already on the logic node;
    //   * WsSubUserOnlineStatus (2005) — a pure connection-registry query
    //     (online platform ids live on the comet), answered inline;
    //   * legacy reqFuncName frames — they never reach this switch.
    // Any publish failure falls through to the inline switch below.
    if (client.capture == null and client.conn_id != 0 and req_id != model.WsSubUserOnlineStatus) {
        if (ws_bus.publishRequest(client, req_id, msg_incr, operation_id, data_bytes)) return;
    }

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
        model.WsSubUserOnlineStatus => conn.handleWSSubUserOnlineStatus(client, req_id, msg_incr, operation_id, data_bytes),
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
        const provider = g_participant_ids_fn orelse break :blk null;
        const ids = provider(signal_req.room_id) catch |err| {
            core.logJson(.{ .event = "ws_signal_participants", .err = @errorName(err) });
            break :blk null;
        };
        core.logJson(.{ .event = "ws_signal_participants", .count = ids.len });
        if (ids.len == 0) break :blk null;
        break :blk ids;
    };

    conn.sendToAuthenticatedPeers(client.user_id, participants, req_id, resp_bytes);

    // Echo the signal back to the sender so clients can confirm delivery.
    model.sendWSResponse(client, req_id, msg_incr, operation_id, 0, "", resp_bytes);
}

fn handleWSLogout(client: *WSClient, req_id: i32, msg_incr: []const u8, operation_id: []const u8, data_bytes: []const u8) void {
    _ = data_bytes;

    const last_connection = conn.markLoggedOut(client);
    if (last_connection) user_mod.setOnline(client.user_id, false);

    model.sendWSResponse(client, req_id, msg_incr, operation_id, 0, "", &[_]u8{});
}
