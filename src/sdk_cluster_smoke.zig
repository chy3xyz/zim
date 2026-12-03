//! Cross-replica smoke: A connects to instance 1, B to instance 2.
//!
//! A sends over WS 1003 on instance 1. Instance 1 has no local B connection, so
//! it publishes a `pg_notify`; instance 2's fanout worker loads the message and
//! pushes 2001 to B. Both instances share one PostgreSQL database.
//!
//! Usage: sdk_cluster_smoke <api1> <ws1> <api2> <ws2>

const std = @import("std");
const sdk = @import("sdk/root.zig");

const host = "127.0.0.1";

pub fn main(init: std.process.Init) !void {
    const allocator = init.gpa;
    const io = init.io;
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len < 5) return error.MissingArguments;
    const api1 = try std.fmt.parseInt(u16, args[1], 10);
    const ws1 = try std.fmt.parseInt(u16, args[2], 10);
    const api2 = try std.fmt.parseInt(u16, args[3], 10);
    const ws2 = try std.fmt.parseInt(u16, args[4], 10);

    const stamp = try randomHex(allocator, io, 8);
    defer allocator.free(stamp);
    const uid_a = try std.fmt.allocPrint(allocator, "cluster_a_{s}", .{stamp});
    defer allocator.free(uid_a);
    const uid_b = try std.fmt.allocPrint(allocator, "cluster_b_{s}", .{stamp});
    defer allocator.free(uid_b);

    var a = sdk.Client.init(allocator, io, host, api1, ws1);
    defer a.deinit();
    var b = sdk.Client.init(allocator, io, host, api2, ws2);
    defer b.deinit();

    try a.register(uid_a, "test1234");
    try a.login(uid_a, "test1234");
    try b.register(uid_b, "test1234");
    try b.login(uid_b, "test1234");

    try postOk(allocator, io, api1, "/friend/add_friend", .{
        .fromUserID = uid_a,
        .toUserID = uid_b,
        .reqMsg = "cluster smoke",
    }, a.token);
    try postOk(allocator, io, api2, "/friend/add_friend_response", .{
        .fromUserID = uid_a,
        .toUserID = uid_b,
        .handleResult = 1,
    }, b.token);

    try a.connect();
    try b.connect();
    std.debug.print("CLUSTER CONNECT PASS (A->1, B->2)\n", .{});

    const text = try std.fmt.allocPrint(allocator, "cross-replica-{s}", .{stamp});
    defer allocator.free(text);
    var sent = try a.sendText(uid_b, text);
    defer sent.deinit(allocator);
    std.debug.print("CLUSTER SEND PASS (1003 on instance 1, serverMsgID={s})\n", .{sent.server_msg_id});

    const pushed = (try b.recvPush()) orelse return error.NoPush;
    defer pushed.freeDecoded(allocator);
    if (!std.mem.eql(u8, pushed.server_msg_id, sent.server_msg_id)) return error.PushServerMsgIDMismatch;
    const expected = try std.fmt.allocPrint(allocator, "{{\"content\":\"{s}\"}}", .{text});
    defer allocator.free(expected);
    if (!std.mem.eql(u8, pushed.content, expected)) return error.PushContentMismatch;

    std.debug.print("CLUSTER FANOUT PASS (2001 delivered by instance 2)\n", .{});
}

fn postOk(
    allocator: std.mem.Allocator,
    io: std.Io,
    api_port: u16,
    path: []const u8,
    body: anytype,
    token: []const u8,
) !void {
    const json = try std.json.Stringify.valueAlloc(allocator, body, .{});
    defer allocator.free(json);
    var parsed = try sdk.http.postParsed(allocator, io, host, api_port, path, json, token);
    defer parsed.deinit();
    if (parsed.value != .object) return error.BadEnvelope;
    if (parsed.value.object.get("errCode")) |code| {
        const value: i64 = switch (code) {
            .integer => |i| i,
            else => 0,
        };
        if (value != 0) {
            std.debug.print("HTTP {s} failed: errCode={d}\n", .{ path, value });
            return error.RequestFailed;
        }
    }
}

fn randomHex(allocator: std.mem.Allocator, io: std.Io, len: usize) ![]u8 {
    const out = try allocator.alloc(u8, len * 2);
    const hex = "0123456789abcdef";
    for (0..len) |i| {
        var one: [1]u8 = undefined;
        try std.Io.randomSecure(io, &one);
        const byte = one[0];
        out[i * 2] = hex[byte >> 4];
        out[i * 2 + 1] = hex[byte & 0x0F];
    }
    return out;
}
