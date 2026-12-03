//! Minimal RFC 6455 WebSocket client (text/binary, ping/pong, masking).
//!
//! The OpenIM client protocol runs over a plain `ws://` socket: a handshake
//! with `userID`, `token`, `platformID` and `compression=gzip`, then binary
//! frames carrying GOB-encoded protobuf messages.

const std = @import("std");

pub const Message = struct {
    opcode: u8,
    payload: []u8,

    pub fn deinit(self: *const Message, allocator: std.mem.Allocator) void {
        allocator.free(self.payload);
    }
};

pub const Error = error{
    HandshakeRejected,
    HandshakeTooLarge,
    ConnectionClosed,
    ProtocolError,
    FrameTooLarge,
    Incomplete,
    InvalidCharacter,
    InvalidEnd,
    NonCanonical,
    Overflow,
} || std.mem.Allocator.Error || std.Io.net.IpAddress.ConnectError || std.Io.Writer.Error;

pub const Conn = struct {
    io: std.Io,
    stream: std.Io.net.Stream,

    pub fn connect(
        allocator: std.mem.Allocator,
        io: std.Io,
        host: []const u8,
        port: u16,
        query: []const u8,
    ) Error!Conn {
        const addr = try std.Io.net.IpAddress.parseIp4(host, port);
        const stream = try addr.connect(io, .{ .mode = .stream });

        var key_bytes: [16]u8 = undefined;
        std.Io.randomSecure(io, &key_bytes) catch return error.HandshakeRejected;
        var key_b64: [std.base64.standard.Encoder.calcSize(16)]u8 = undefined;
        const key = std.base64.standard.Encoder.encode(&key_b64, &key_bytes);

        var req: std.Io.Writer.Allocating = try .initCapacity(allocator, 512);
        defer req.deinit();
        try req.writer.print(
            "GET /?{s} HTTP/1.1\r\nHost: {s}:{d}\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: {s}\r\nSec-WebSocket-Version: 13\r\n\r\n",
            .{ query, host, port, key },
        );

        var conn = Conn{ .io = io, .stream = stream };
        errdefer conn.close();
        var wbuf: [2048]u8 = undefined;
        var sw = stream.writer(io, &wbuf);
        try sw.interface.writeAll(req.writer.buffered());
        try sw.interface.flush();

        // Read the HTTP response byte-by-byte so no WebSocket frame is consumed.
        var head: [8192]u8 = undefined;
        var len: usize = 0;
        while (len < head.len) {
            var one: [1]u8 = undefined;
            try conn.readExact(one[0..]);
            head[len] = one[0];
            len += 1;
            if (len >= 4 and std.mem.eql(u8, head[len - 4 .. len], "\r\n\r\n")) break;
        }
        if (len == head.len) return error.HandshakeTooLarge;
        const status_line_end = std.mem.indexOf(u8, head[0..len], "\r\n") orelse return error.HandshakeRejected;
        const status_line = head[0..status_line_end];
        if (std.mem.indexOf(u8, status_line, " 101 ") == null) return error.HandshakeRejected;
        return conn;
    }

    pub fn close(self: *Conn) void {
        self.stream.close(self.io);
    }

    /// Send a binary frame (client frames are masked per RFC 6455).
    pub fn sendBinary(self: *Conn, payload: []const u8) Error!void {
        return self.sendFrame(0x2, payload);
    }

    fn sendFrame(self: *Conn, opcode: u8, payload: []const u8) Error!void {
        var header: [14]u8 = undefined;
        var hlen: usize = 2;
        header[0] = 0x80 | opcode;
        if (payload.len < 126) {
            header[1] = 0x80 | @as(u8, @intCast(payload.len));
        } else if (payload.len <= 0xFFFF) {
            header[1] = 0x80 | 126;
            header[2] = @intCast((payload.len >> 8) & 0xFF);
            header[3] = @intCast(payload.len & 0xFF);
            hlen = 4;
        } else {
            header[1] = 0x80 | 127;
            var shift: u6 = 56;
            var idx: usize = 2;
            while (idx < 10) : (idx += 1) {
                header[idx] = @intCast((payload.len >> shift) & 0xFF);
                if (shift >= 8) shift -= 8 else shift = 0;
            }
            hlen = 10;
        }
        var mask: [4]u8 = undefined;
        std.Io.randomSecure(self.io, &mask) catch return error.ConnectionClosed;
        @memcpy(header[hlen..][0..4], &mask);
        hlen += 4;

        var out: std.Io.Writer.Allocating = try .initCapacity(std.heap.page_allocator, hlen + payload.len);
        defer out.deinit();
        try out.writer.writeAll(header[0..hlen]);
        var i: usize = 0;
        while (i < payload.len) : (i += 1) {
            try out.writer.writeByte(payload[i] ^ mask[i % 4]);
        }
        var wbuf: [4096]u8 = undefined;
        var sw = self.stream.writer(self.io, &wbuf);
        try sw.interface.writeAll(out.writer.buffered());
        try sw.interface.flush();
    }

    /// Receive the next data frame, answering ping frames transparently.
    pub fn recv(self: *Conn, allocator: std.mem.Allocator) Error!Message {
        var acc: std.ArrayList(u8) = .empty;
        errdefer acc.deinit(allocator);
        var opcode: u8 = 0;
        var fin = false;
        while (!fin) {
            var first: [2]u8 = undefined;
            try self.readExact(first[0..]);
            fin = (first[0] & 0x80) != 0;
            const frame_opcode = first[0] & 0x0F;
            const masked = (first[1] & 0x80) != 0;
            var length: u64 = first[1] & 0x7F;
            if (length == 126) {
                var ext: [2]u8 = undefined;
                try self.readExact(ext[0..]);
                length = std.mem.readInt(u16, &ext, .big);
            } else if (length == 127) {
                var ext: [8]u8 = undefined;
                try self.readExact(ext[0..]);
                length = std.mem.readInt(u64, &ext, .big);
            }
            if (length > 16 * 1024 * 1024) return error.FrameTooLarge;
            var mask: [4]u8 = .{ 0, 0, 0, 0 };
            if (masked) try self.readExact(mask[0..]);
            const start = acc.items.len;
            try acc.resize(allocator, start + @as(usize, @intCast(length)));
            try self.readExact(acc.items[start..]);
            if (masked) {
                for (acc.items[start..], 0..) |*b, idx| b.* ^= mask[idx % 4];
            }

            switch (frame_opcode) {
                0x9 => { // ping
                    try self.sendFrame(0xA, acc.items[start..]);
                    acc.shrinkRetainingCapacity(start);
                    fin = false;
                    continue;
                },
                0x8 => return error.ConnectionClosed,
                0xA => { // pong
                    acc.shrinkRetainingCapacity(start);
                    fin = false;
                    continue;
                },
                0x0 => {}, // continuation
                else => opcode = frame_opcode,
            }
        }
        if (opcode == 0) opcode = 0x2;
        return .{ .opcode = opcode, .payload = try acc.toOwnedSlice(allocator) };
    }

    fn readExact(self: *Conn, buf: []u8) Error!void {
        var off: usize = 0;
        while (off < buf.len) {
            var iov = [1][]u8{buf[off..]};
            const n = self.stream.read(self.io, iov[0..]) catch return error.ConnectionClosed;
            if (n == 0) return error.ConnectionClosed;
            off += n;
        }
    }
};
