//! End-to-end smoke for the Zig OpenIM SDK core.
//!
//! Exercises the same wire path as the official Go SDK:
//!   register/login -> friend setup -> `?compression=gzip` GOB handshake
//!   -> 1001 GetMaxSeq -> 1003 SendMsg -> 2001 push delivery.
//!
//! Usage: zig-out/bin/sdk_smoke [api_port] [ws_port]

const std = @import("std");
const sdk = @import("sdk/root.zig");

const host = "127.0.0.1";

pub fn main(init: std.process.Init) !void {
    const allocator = init.gpa;
    const io = init.io;
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    const api_port: u16 = if (args.len > 1) try std.fmt.parseInt(u16, args[1], 10) else 10000;
    const ws_port: u16 = if (args.len > 2) try std.fmt.parseInt(u16, args[2], 10) else 10001;

    const stamp = try randomHex(allocator, io, 8);
    defer allocator.free(stamp);
    const uid_a = try std.fmt.allocPrint(allocator, "zig_sdk_a_{s}", .{stamp});
    defer allocator.free(uid_a);
    const uid_b = try std.fmt.allocPrint(allocator, "zig_sdk_b_{s}", .{stamp});
    defer allocator.free(uid_b);

    var a = sdk.Client.init(allocator, io, host, api_port, ws_port);
    defer a.deinit();
    var b = sdk.Client.init(allocator, io, host, api_port, ws_port);
    defer b.deinit();

    try a.register(uid_a, "test1234");
    try a.login(uid_a, "test1234");
    try b.register(uid_b, "test1234");
    try b.login(uid_b, "test1234");

    try postOk(allocator, io, api_port, "/friend/add_friend", .{
        .fromUserID = uid_a,
        .toUserID = uid_b,
        .reqMsg = "zig sdk smoke",
    }, a.token);
    try postOk(allocator, io, api_port, "/friend/add_friend_response", .{
        .fromUserID = uid_a,
        .toUserID = uid_b,
        .handleResult = 1,
    }, b.token);

    try a.connect();
    try b.connect();
    std.debug.print("ZIG SDK CONNECT PASS (gzip GOB)\n", .{});

    const max_seq = try a.getMaxSeq();
    std.debug.print("ZIG SDK MAXSEQ PASS (1001, maxSeq={d})\n", .{max_seq});

    const text = try std.fmt.allocPrint(allocator, "hello-from-zig-sdk-{s}", .{stamp});
    defer allocator.free(text);
    var sent = try a.sendText(uid_b, text);
    defer sent.deinit(allocator);
    std.debug.print("ZIG SDK SEND PASS (1003, serverMsgID={s})\n", .{sent.server_msg_id});

    const pushed = (try b.recvPush()) orelse return error.NoPush;
    defer pushed.freeDecoded(allocator);
    if (!std.mem.eql(u8, pushed.server_msg_id, sent.server_msg_id)) {
        std.debug.print("PUSH MISMATCH sent={s} pushed={s} ct={d} content={s}\n", .{ sent.server_msg_id, pushed.server_msg_id, pushed.content_type, pushed.content });
        return error.PushServerMsgIDMismatch;
    }
    const expected_content = try std.fmt.allocPrint(allocator, "{{\"content\":\"{s}\"}}", .{text});
    defer allocator.free(expected_content);
    if (!std.mem.eql(u8, pushed.content, expected_content)) return error.PushContentMismatch;
    if (pushed.content_type != 101) return error.PushContentTypeMismatch;

    std.debug.print("ZIG SDK PUSH PASS (2001, content={s})\n", .{pushed.content});

    // System notification push: A creates a group with B while B is connected.
    // B must receive a 2001 `notificationMsgs` entry with contentType 1501.
    const gid = try std.fmt.allocPrint(allocator, "sdk_grp_{s}", .{stamp});
    defer allocator.free(gid);
    try postOk(allocator, io, api_port, "/group/create_group", .{
        .groupID = gid,
        .groupName = "sdk notify",
        .creatorUserID = uid_a,
        .memberUserIDs = &.{uid_b},
    }, a.token);
    const note = (try b.recvNotificationPush()) orelse return error.NoNotificationPush;
    defer note.freeDecoded(allocator);
    if (note.content_type != 1501) return error.NotificationTypeMismatch;
    std.debug.print("ZIG SDK NOTIFY PASS (2001 notificationMsgs, ct={d})\n", .{note.content_type});

    std.debug.print("ZIG SDK E2E PASS\n", .{});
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
