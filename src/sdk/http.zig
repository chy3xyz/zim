//! Minimal HTTP/1.1 client used by the Zig OpenIM SDK core.
//!
//! Only what the SDK actually needs: JSON POST with an optional `token`
//! header, `Connection: close`, and a `Content-Length` body. The official Go
//! SDK talks to the same endpoints through net/http, so this keeps the wire
//! behaviour identical without pulling in a TLS stack.

const std = @import("std");

pub const Response = struct {
    status: u16,
    body: []u8,

    pub fn deinit(self: *const Response, allocator: std.mem.Allocator) void {
        allocator.free(self.body);
    }
};

pub const Error = error{
    MalformedHttp,
    EmptyResponse,
    ConnectionClosed,
    ReadFailed,
    Incomplete,
    InvalidCharacter,
    InvalidEnd,
    NonCanonical,
    Overflow,
} || std.mem.Allocator.Error || std.Io.net.IpAddress.ConnectError || std.Io.Writer.Error;

/// POST a JSON body to `host:port` and return the status + body.
pub fn postJson(
    allocator: std.mem.Allocator,
    io: std.Io,
    host: []const u8,
    port: u16,
    path: []const u8,
    body: []const u8,
    token: ?[]const u8,
) Error!Response {
    const addr = try std.Io.net.IpAddress.parseIp4(host, port);
    const stream = try addr.connect(io, .{ .mode = .stream });
    defer stream.close(io);

    var req: std.Io.Writer.Allocating = try .initCapacity(allocator, 512 + body.len);
    defer req.deinit();
    const w = &req.writer;
    try w.print(
        "POST {s} HTTP/1.1\r\nHost: {s}:{d}\r\nContent-Type: application/json\r\nContent-Length: {d}\r\nConnection: close\r\n",
        .{ path, host, port, body.len },
    );
    if (token) |t| try w.print("token: {s}\r\n", .{t});
    try w.writeAll("\r\n");
    try w.writeAll(body);

    var wbuf: [4096]u8 = undefined;
    var sw = stream.writer(io, &wbuf);
    try sw.interface.writeAll(w.buffered());
    try sw.interface.flush();

    var rbuf: [8192]u8 = undefined;
    var sr = stream.reader(io, &rbuf);
    var out: std.Io.Writer.Allocating = try .initCapacity(allocator, 1024);
    defer out.deinit();
    _ = sr.interface.streamRemaining(&out.writer) catch return error.ReadFailed;

    const raw = out.writer.buffered();
    if (raw.len == 0) return error.EmptyResponse;
    const header_end = std.mem.indexOf(u8, raw, "\r\n\r\n") orelse return error.MalformedHttp;
    const head = raw[0..header_end];
    var status: u16 = 0;
    if (std.mem.indexOfScalar(u8, head, ' ')) |sp| {
        const rest = head[sp + 1 ..];
        const end = std.mem.indexOfScalar(u8, rest, ' ') orelse rest.len;
        status = std.fmt.parseInt(u16, rest[0..end], 10) catch 0;
    }
    return .{ .status = status, .body = try allocator.dupe(u8, raw[header_end + 4 ..]) };
}

/// POST and parse the response body as JSON. Callers inspect `errCode`.
pub fn postParsed(
    allocator: std.mem.Allocator,
    io: std.Io,
    host: []const u8,
    port: u16,
    path: []const u8,
    body: []const u8,
    token: ?[]const u8,
) Error!std.json.Parsed(std.json.Value) {
    var resp = try postJson(allocator, io, host, port, path, body, token);
    defer resp.deinit(allocator);
    return std.json.parseFromSlice(std.json.Value, allocator, resp.body, .{}) catch error.MalformedHttp;
}
