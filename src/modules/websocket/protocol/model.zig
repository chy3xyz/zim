const std = @import("std");
const core = @import("core");
const gob = @import("../../gob.zig");
const gzip = @import("gzip.zig");

// OpenIM WebSocket protocol constants
pub const WSGetNewestSeq = 1001;
pub const WSPullMsgBySeqList = 1002;
pub const WSSendMsg = 1003;
pub const WSSendSignalMsg = 1004;
pub const WSPullMsg = 1005;
pub const WSGetConvMaxReadSeq = 1006;
pub const WsPullConvLastMessage = 1007;
pub const WSPushMsg = 2001;
pub const WSKickOnlineMsg = 2002;
pub const WsLogoutMsg = 2003;
pub const WsSetBackgroundStatus = 2004;
pub const WsSubUserOnlineStatus = 2005;
pub const WSServerConfigMsg = 2100;
pub const WSDataError = 3001;

// WebSocket frame opcodes
pub const OpCode = enum(u4) {
    continuation = 0x0,
    text = 0x1,
    binary = 0x2,
    close = 0x8,
    ping = 0x9,
    pong = 0xA,
};

// Client connection
pub const WSClient = struct {
    stream: std.Io.net.Stream,
    /// zmodu WsFramer pointer — set for zmodu-managed connections.
    /// When set, all frame writes go through the framer (text/binary aware).
    framer: ?*anyopaque = null,
    user_id: []const u8 = "",
    is_authenticated: bool = false,
    platform_id: i32 = 0,
    is_background: bool = false,
    is_gob_client: bool = false,
    compression_gzip: bool = false,
    /// Stable per-process connection id (Phase 106 P2): assigned by ws_conn
    /// at connect time and carried in bus envelopes so a logic node can
    /// address its captured frames back to the owning comet connection.
    /// 0 = unassigned (tests, pre-connect legacy login path).
    conn_id: u64 = 0,
    /// Phase 2 bus dispatch: when set, `sendFrame` records the final wire
    /// bytes (opcode + payload, post-gzip) instead of writing a socket.
    /// Only the logic-side virtual client carries a capture buffer; the
    /// comet-side real client always writes through the framer/stream.
    capture: ?*CaptureBuffer = null,

    pub fn sendText(self: *WSClient, payload: []const u8) !void {
        try self.sendFrame(0x1, payload);
    }

    pub fn sendBinary(self: *WSClient, payload: []const u8) !void {
        try self.sendFrame(0x2, payload);
    }

    pub fn sendFrame(self: *WSClient, opcode: u8, payload: []const u8) !void {
        var send_payload = payload;
        var send_opcode = opcode;
        var compressed: ?[]u8 = null;
        defer if (compressed) |c| core.getAllocator().free(c);

        if (self.compression_gzip) {
            compressed = try gzip.compress(core.getAllocator(), payload);
            send_payload = compressed.?;
            // Compressed bytes are not UTF-8; the SDK expects a binary frame
            // and decompresses based on the negotiated connection flag.
            send_opcode = 0x2;
        }

        // Phase 2 bus dispatch: a virtual (logic-side) client records the
        // final wire bytes for the resp envelope instead of touching a
        // socket. The comet replays them verbatim via `sendRawFrame`, so
        // gzip/GOB encoding is decided exactly once — here, from the flags
        // copied into the envelope.
        if (self.capture) |cap| {
            try cap.appendFrame(send_opcode, send_payload);
            return;
        }

        try self.sendRawFrame(send_opcode, send_payload);
    }

    /// Write already-encoded wire bytes (no gzip re-compression). Used by
    /// `sendFrame` for live clients and by the bus resp path to replay
    /// frames captured on the logic node.
    pub fn sendRawFrame(self: *WSClient, opcode: u8, payload: []const u8) !void {
        if (self.framer) |f| {
            const framer: *@import("zmodu").im.WsFramer = @ptrCast(@alignCast(f));
            if (opcode == 0x2) return framer.writeBinary(payload);
            return framer.writeText(payload);
        }
        var header_buf: [14]u8 = undefined;
        var header_len: usize = 2;

        header_buf[0] = 0x80 | opcode; // FIN = 1

        if (payload.len < 126) {
            header_buf[1] = @intCast(payload.len);
        } else if (payload.len < 65536) {
            header_buf[1] = 126;
            std.mem.writeInt(u16, header_buf[2..4], @intCast(payload.len), .big);
            header_len = 4;
        } else {
            header_buf[1] = 127;
            std.mem.writeInt(u64, header_buf[2..10], @intCast(payload.len), .big);
            header_len = 10;
        }

        var write_buf: [4096]u8 = undefined;
        var w = self.stream.writer(g_io, &write_buf);
        try w.interface.writeAll(header_buf[0..header_len]);
        try w.interface.writeAll(payload);
    }

    pub fn close(self: *WSClient) void {
        // zmodu's connection fiber owns the socket; it closes on disconnect.
        if (self.framer != null) return;
        self.stream.close(g_io);
    }
};

/// One captured wire frame from a virtual (bus-dispatched) client: final
/// opcode + payload bytes exactly as `sendFrame` would have written them.
pub const CapturedFrame = struct {
    opcode: u8,
    payload: []const u8,
};

/// Records every frame a virtual client "sends". Allocated strings are
/// duped into the buffer's allocator (a per-request arena on the logic
/// worker), so the buffer is valid until that arena is torn down.
pub const CaptureBuffer = struct {
    allocator: std.mem.Allocator,
    frames: std.ArrayList(CapturedFrame) = .empty,

    pub fn appendFrame(self: *CaptureBuffer, opcode: u8, payload: []const u8) !void {
        try self.frames.append(self.allocator, .{
            .opcode = opcode,
            .payload = try self.allocator.dupe(u8, payload),
        });
    }
};

/// One peer-delivery a business handler requested through
/// `sendToAuthenticatedPeers` while a capture was active (Phase 2). When
/// `user_id` is empty the frame is a broadcast to every authenticated
/// client except `except_user_id` (the legacy null-participants path).
pub const PeerFrame = struct {
    user_id: []const u8 = "",
    except_user_id: []const u8 = "",
    req_id: i32 = 0,
    payload: []const u8 = "",
};

/// Thread-local peer-frame sink, set by the bus logic worker around the
/// business handler invocation. `sendToAuthenticatedPeers` checks it: with
/// a sink active it records peer frames instead of writing sockets the
/// logic node may not even hold.
pub const PeerCapture = struct {
    allocator: std.mem.Allocator,
    frames: std.ArrayList(PeerFrame) = .empty,

    pub fn appendPeer(self: *PeerCapture, user_id: []const u8, except_user_id: []const u8, req_id: i32, payload: []const u8) !void {
        try self.frames.append(self.allocator, .{
            .user_id = try self.allocator.dupe(u8, user_id),
            .except_user_id = try self.allocator.dupe(u8, except_user_id),
            .req_id = req_id,
            .payload = try self.allocator.dupe(u8, payload),
        });
    }
};

threadlocal var g_peer_capture: ?*PeerCapture = null;

pub fn getPeerCapture() ?*PeerCapture {
    return g_peer_capture;
}

pub fn setPeerCapture(cap: ?*PeerCapture) void {
    g_peer_capture = cap;
}

pub const Frame = struct {
    opcode: u8,
    payload: []const u8,
};

// Global Io instance (needed by WSClient.sendFrame)
var g_io: std.Io = undefined;
var g_io_set = false;

pub fn setIo(io: std.Io) void {
    g_io = io;
    g_io_set = true;
}

pub fn isIoSet() bool {
    return g_io_set;
}

pub fn getIo() std.Io {
    return g_io;
}

// Send WebSocket response (GOB or JSON depending on client type)
pub fn sendWSResponse(client: *WSClient, req_id: i32, msg_incr: []const u8, operation_id: []const u8, err_code: i32, err_msg: []const u8, data_bytes: []const u8) void {
    if (client.is_gob_client) {
        // GOB response: data contains raw protobuf bytes
        const resp = gob.GeneralWsResp{
            .req_identifier = req_id,
            .err_code = err_code,
            .err_msg = err_msg,
            .msg_incr = msg_incr,
            .operation_id = operation_id,
            .data = data_bytes,
        };
        const encoded = gob.encodeResp(resp, core.getAllocator()) catch {
            std.log.err("[WebSocket] Failed to encode GOB response", .{});
            return;
        };
        defer core.getAllocator().free(encoded);
        client.sendBinary(encoded) catch {};
    } else {
        // JSON response: data contains base64-encoded protobuf
        const encoder = std.base64.standard.Encoder;
        var b64_buf: [65536]u8 = undefined;
        const b64_data = encoder.encode(&b64_buf, data_bytes);

        const response = std.fmt.allocPrint(core.getAllocator(), "{{\"reqIdentifier\":{d},\"msgIncr\":\"{s}\",\"operationID\":\"{s}\",\"errCode\":{d},\"errMsg\":\"{s}\",\"data\":\"{s}\"}}", .{ req_id, msg_incr, operation_id, err_code, err_msg, b64_data }) catch return;
        defer core.getAllocator().free(response);

        client.sendText(response) catch {};
    }
}

pub fn sendWSError(client: *WSClient, req_id: i32, msg_incr: []const u8, err_code: i32, err_msg: []const u8, operation_id: ?[]const u8) void {
    const op_id = operation_id orelse "";
    sendWSResponse(client, req_id, msg_incr, op_id, err_code, err_msg, &[_]u8{});
}

pub fn sendError(client: *WSClient, err_msg: []const u8) void {
    const response = std.fmt.allocPrint(core.getAllocator(), "{{\"errCode\":500,\"errMsg\":\"{s}\",\"data\":null}}", .{err_msg}) catch return;
    defer core.getAllocator().free(response);
    client.sendText(response) catch {};
}
