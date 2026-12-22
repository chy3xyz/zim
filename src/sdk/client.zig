//! Zig implementation of the OpenIM SDK wire protocol.
//!
//! Scope: the transport-facing half of the official Go SDK (`openim-sdk-core`)
//! that a server needs to stay compatible with — login, the GOB/gzip
//! WebSocket session, 1001 max-seq, 1003 send, and 2001 push reception.
//! Local SQLite storage, listeners and UI-facing callbacks are intentionally
//! out of scope.

const std = @import("std");
const gob = @import("../modules/gob.zig");
const gzip = @import("../modules/websocket/protocol/gzip.zig");
const sdkws = @import("sdkws");
const pb = sdkws.pb;
const http = @import("http.zig");
const ws = @import("ws.zig");

pub const SendResult = struct {
    server_msg_id: []u8,
    send_time: i64,

    pub fn deinit(self: *const SendResult, allocator: std.mem.Allocator) void {
        allocator.free(self.server_msg_id);
    }
};

pub const Error = error{
    LoginFailed,
    RegisterFailed,
    FriendRequestFailed,
    WsNotConnected,
    SendRejected,
    NoResponse,
    PushDecodeFailed,
    EntropyUnavailable,
} || http.Error || ws.Error || std.mem.Allocator.Error;

pub const Client = struct {
    allocator: std.mem.Allocator,
    io: std.Io,
    host: []const u8,
    port: u16,
    api_port: u16,
    user_id: []u8 = &.{},
    token: []u8 = &.{},
    conn: ?ws.Conn = null,

    pub fn init(
        allocator: std.mem.Allocator,
        io: std.Io,
        host: []const u8,
        api_port: u16,
        ws_port: u16,
    ) Client {
        return .{ .allocator = allocator, .io = io, .host = host, .port = ws_port, .api_port = api_port };
    }

    pub fn deinit(self: *Client) void {
        if (self.conn) |*c| c.close();
        self.conn = null;
        if (self.user_id.len > 0) self.allocator.free(self.user_id);
        if (self.token.len > 0) self.allocator.free(self.token);
        self.user_id = &.{};
        self.token = &.{};
    }

    /// POST /account/register. Duplicate accounts are treated as success.
    pub fn register(self: *Client, account: []const u8, password: []const u8) Error!void {
        const body = try std.json.Stringify.valueAlloc(self.allocator, .{
            .platform = 1,
            .user = .{
                .nickname = account,
                .password = password,
                .account = account,
            },
        }, .{});
        defer self.allocator.free(body);
        var parsed = http.postParsed(self.allocator, self.io, self.host, self.api_port, "/account/register", body, null) catch return error.RegisterFailed;
        parsed.deinit();
    }

    /// POST /account/login and remember the returned token.
    pub fn login(self: *Client, account: []const u8, password: []const u8) Error!void {
        const body = try std.json.Stringify.valueAlloc(self.allocator, .{
            .account = account,
            .password = password,
            .platform = 1,
        }, .{});
        defer self.allocator.free(body);
        var parsed = http.postParsed(self.allocator, self.io, self.host, self.api_port, "/account/login", body, null) catch return error.LoginFailed;
        defer parsed.deinit();

        const root = parsed.value.object;
        if (root.get("errCode")) |code| {
            const value: i64 = switch (code) {
                .integer => |i| i,
                else => 0,
            };
            if (value != 0) return error.LoginFailed;
        }
        const data = root.get("data") orelse return error.LoginFailed;
        if (data != .object) return error.LoginFailed;
        const token = data.object.get("imToken") orelse return error.LoginFailed;
        if (self.token.len > 0) self.allocator.free(self.token);
        self.token = try self.allocator.dupe(u8, token.string);
        if (self.user_id.len > 0) self.allocator.free(self.user_id);
        self.user_id = try self.allocator.dupe(u8, account);
    }

    /// Establish the compressed GOB WebSocket session exactly like the
    /// official SDK: every auth field travels as `?v=<base64url(JSON)>`.
    pub fn connect(self: *Client) Error!void {
        if (self.conn != null) return;
        const op = try randomHex(self.allocator, self.io, 8);
        defer self.allocator.free(op);
        const payload = try std.json.Stringify.valueAlloc(self.allocator, .{
            .userID = self.user_id,
            .token = self.token,
            .platformID = 1,
            .operationID = op,
            .background = false,
            .groupNotificationPrune = true,
            .compression = "gzip",
        }, .{});
        defer self.allocator.free(payload);
        const encoded_len = std.base64.url_safe_no_pad.Encoder.calcSize(payload.len);
        const encoded = try self.allocator.alloc(u8, encoded_len);
        defer self.allocator.free(encoded);
        _ = std.base64.url_safe_no_pad.Encoder.encode(encoded, payload);
        const query = try std.fmt.allocPrint(self.allocator, "v={s}", .{encoded});
        defer self.allocator.free(query);
        self.conn = try ws.Conn.connect(self.allocator, self.io, self.host, self.port, query);
    }

    /// Send a text message over 1003 and return the assigned server message ID.
    pub fn sendText(self: *Client, recv_id: []const u8, text: []const u8) Error!SendResult {
        const conn = &(self.conn orelse return error.WsNotConnected);
        const content = try std.json.Stringify.valueAlloc(self.allocator, .{ .content = text }, .{});
        defer self.allocator.free(content);

        const client_msg_id = try randomHex(self.allocator, self.io, 16);
        defer self.allocator.free(client_msg_id);
        const operation_id = try randomHex(self.allocator, self.io, 12);
        defer self.allocator.free(operation_id);

        const msg = sdkws.MsgData{
            .send_id = self.user_id,
            .recv_id = recv_id,
            .client_msg_id = client_msg_id,
            .session_type = 1,
            .msg_from = 100,
            .content_type = 101,
            .content = content,
            .sender_platform_id = 1,
            .sender_nickname = self.user_id,
            .options = &.{
                .{ .key = "isHistory", .value = true },
                .{ .key = "isPersistent", .value = true },
                .{ .key = "isSenderSync", .value = true },
                .{ .key = "isUnreadCount", .value = true },
                .{ .key = "isOfflinePush", .value = true },
                .{ .key = "isNotNotification", .value = false },
            },
        };
        const payload = try msg.encode(self.allocator);
        defer self.allocator.free(payload);

        const req = gob.GeneralWsReq{
            .req_identifier = 1003,
            .token = self.token,
            .send_id = self.user_id,
            .operation_id = operation_id,
            .msg_incr = "",
            .data = payload,
        };
        const encoded = try gob.encodeReq(req, self.allocator);
        defer self.allocator.free(encoded);
        const compressed = try gzip.compress(self.allocator, encoded);
        defer self.allocator.free(compressed);
        try conn.sendBinary(compressed);

        const resp = try self.readGobResponse(1003);
        defer gob.freeResp(resp, self.allocator);
        if (resp.err_code != 0) return error.SendRejected;
        return decodeSendResp(self.allocator, resp.data);
    }

    /// 1001 GetMaxSeq for a conversation owner.
    pub fn getMaxSeq(self: *Client) Error!i64 {
        const conn = &(self.conn orelse return error.WsNotConnected);
        const payload = try (sdkws.GetMaxSeqReq{ .user_id = self.user_id }).encode(self.allocator);
        defer self.allocator.free(payload);
        const req = gob.GeneralWsReq{
            .req_identifier = 1001,
            .token = self.token,
            .send_id = self.user_id,
            .operation_id = "zig-sdk-maxseq",
            .msg_incr = "",
            .data = payload,
        };
        const encoded = try gob.encodeReq(req, self.allocator);
        defer self.allocator.free(encoded);
        const compressed = try gzip.compress(self.allocator, encoded);
        defer self.allocator.free(compressed);
        try conn.sendBinary(compressed);

        const resp = try self.readGobResponse(1001);
        defer gob.freeResp(resp, self.allocator);
        if (resp.err_code != 0) return error.SendRejected;
        var dec = pb.Decoder.init(resp.data);
        var max_seq: i64 = 0;
        while (!dec.eof()) {
            const tag = dec.decodeTag() catch break;
            if (tag.field_number == 1) {
                max_seq = @intCast(dec.decodeVarint() catch 0);
            } else {
                dec.skipField(tag.wire_type) catch break;
            }
        }
        return max_seq;
    }

    /// Wait for a 2001 push message. Returns null for unrelated frames.
    pub fn recvPush(self: *Client) Error!?sdkws.MsgData {
        const conn = &(self.conn orelse return error.WsNotConnected);
        while (true) {
            var frame = try conn.recv(self.allocator);
            defer frame.deinit(self.allocator);
            if (frame.opcode != 0x2) continue; // skip JSON frames (legacy clients)
            const plain = gzip.decompress(self.allocator, frame.payload) catch continue;
            defer self.allocator.free(plain);
            const resp = gob.decodeResp(plain, self.allocator) catch continue;
            defer gob.freeResp(resp, self.allocator);
            if (resp.req_identifier != 2001 or resp.err_code != 0) continue;
            var push = sdkws.PushMessages.decode(resp.data, self.allocator) catch return error.PushDecodeFailed;
            // Normal messages only: system tips live in `notification_msgs`
            // and must not satisfy a `recvPush` (use recvNotificationPush).
            const msg = takeFirstEntry(&push.msgs, self.allocator);
            freeEntries(push.notification_msgs, self.allocator);
            if (msg) |m| return m;
        }
    }

    /// Wait for a 2001 push delivered through `notificationMsgs` (friend/group
    /// tips). Mirrors `recvPush`, but reads the notification map.
    pub fn recvNotificationPush(self: *Client) Error!?sdkws.MsgData {
        const conn = &(self.conn orelse return error.WsNotConnected);
        while (true) {
            var frame = try conn.recv(self.allocator);
            defer frame.deinit(self.allocator);
            if (frame.opcode != 0x2) continue;
            const plain = gzip.decompress(self.allocator, frame.payload) catch continue;
            defer self.allocator.free(plain);
            const resp = gob.decodeResp(plain, self.allocator) catch continue;
            defer gob.freeResp(resp, self.allocator);
            if (resp.req_identifier != 2001 or resp.err_code != 0) continue;
            var push = sdkws.PushMessages.decode(resp.data, self.allocator) catch return error.PushDecodeFailed;
            if (takeFirstEntry(&push.notification_msgs, self.allocator)) |msg| {
                freeEntries(push.msgs, self.allocator);
                return msg;
            }
            freeEntries(push.msgs, self.allocator);
        }
    }

    fn readGobResponse(self: *Client, want: i32) Error!gob.GeneralWsResp {
        const conn = &(self.conn orelse return error.WsNotConnected);
        var guard: usize = 0;
        while (guard < 32) : (guard += 1) {
            var frame = try conn.recv(self.allocator);
            defer frame.deinit(self.allocator);
            if (frame.opcode != 0x2) continue;
            const plain = gzip.decompress(self.allocator, frame.payload) catch continue;
            defer self.allocator.free(plain);
            const resp = gob.decodeResp(plain, self.allocator) catch continue;
            if (resp.req_identifier != want) {
                gob.freeResp(resp, self.allocator);
                continue;
            }
            return resp;
        }
        return error.NoResponse;
    }
};

fn takeFirstEntry(entries: *[]const sdkws.PushMsgsEntry, allocator: std.mem.Allocator) ?sdkws.MsgData {
    const list = entries.*;
    if (list.len == 0) {
        allocator.free(list);
        entries.* = &.{};
        return null;
    }
    const first = list[0];
    for (list[1..]) |e| e.deinit(allocator);
    allocator.free(list);
    entries.* = &.{};

    const pull = first.pull;
    if (pull.msgs.len == 0) {
        allocator.free(first.conversation_id);
        allocator.free(pull.msgs);
        return null;
    }
    const msg = pull.msgs[0];
    for (pull.msgs[1..]) |m| m.freeDecoded(allocator);
    allocator.free(pull.msgs);
    allocator.free(first.conversation_id);
    return msg;
}

fn freeEntries(entries: []const sdkws.PushMsgsEntry, allocator: std.mem.Allocator) void {
    for (entries) |e| e.deinit(allocator);
    allocator.free(entries);
}

fn randomHex(allocator: std.mem.Allocator, io: std.Io, len: usize) ![]u8 {
    const out = try allocator.alloc(u8, len * 2);
    const hex = "0123456789abcdef";
    for (0..len) |i| {
        var one: [1]u8 = undefined;
        try std.Io.randomSecure(io, &one);
        const b = one[0];
        out[i * 2] = hex[b >> 4];
        out[i * 2 + 1] = hex[b & 0x0F];
    }
    return out;
}

fn decodeSendResp(allocator: std.mem.Allocator, data: []const u8) Error!SendResult {
    var result = SendResult{ .server_msg_id = &.{}, .send_time = 0 };
    var dec = pb.Decoder.init(data);
    while (!dec.eof()) {
        const tag = dec.decodeTag() catch break;
        switch (tag.field_number) {
            1 => {
                const bytes = dec.decodeBytesSlice() catch return error.SendRejected;
                result.server_msg_id = try allocator.dupe(u8, bytes);
            },
            3 => result.send_time = @intCast(dec.decodeVarint() catch 0),
            else => dec.skipField(tag.wire_type) catch break,
        }
    }
    if (result.server_msg_id.len == 0) return error.SendRejected;
    return result;
}
