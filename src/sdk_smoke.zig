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
    // 1501 (created) and 1509 (member joined) tips race on the async bus;
    // wait for the 1501 specifically instead of assuming arrival order.
    try expectNotify(&b, allocator, 1501, "GROUPCREATED 1501");

    // ── System-notification wiring (Phase 112): each step triggers one
    // tip type and asserts it on the receiving client's notification
    // queue. expectNotify skips unrelated queued tips (group tips fan
    // out to every member, so queues legitimately interleave).
    try postOk(allocator, io, api_port, "/group/set_group_info", .{
        .groupID = gid,
        .groupName = "sdk notify renamed",
    }, a.token);
    try expectNotify(&b, allocator, 1502, "GROUPINFO 1502");

    try postOk(allocator, io, api_port, "/group/mute_group", .{
        .groupID = gid,
    }, a.token);
    try expectNotify(&b, allocator, 1514, "GROUPMUTE 1514");
    try postOk(allocator, io, api_port, "/group/cancel_mute_group", .{
        .groupID = gid,
    }, a.token);
    try expectNotify(&b, allocator, 1515, "GROUPUNMUTE 1515");

    try postOk(allocator, io, api_port, "/group/set_group_member_info", .{
        .groupID = gid,
        .userID = uid_b,
        .nickname = "bee",
    }, a.token);
    try expectNotify(&b, allocator, 1516, "MEMBERINFO 1516");

    // Group read receipt (2155): A sends a group message over HTTP, B
    // marks it read by seq (the generic SDK path), A gets the 2155 tip.
    try postOk(allocator, io, api_port, "/msg/send_msg", .{
        .sendID = uid_a,
        .groupID = gid,
        .clientMsgID = "sdk-grp-receipt",
        .sessionType = 2,
        .contentType = 101,
        .content = "{\"content\":\"grp receipt\"}",
    }, a.token);
    const grp_push = (try b.recvPush()) orelse return error.NoPush;
    defer grp_push.freeDecoded(allocator);
    if (grp_push.content_type != 101) return error.PushContentTypeMismatch;
    const sg_conv = try std.fmt.allocPrint(allocator, "sg_{s}", .{gid});
    defer allocator.free(sg_conv);
    try postOk(allocator, io, api_port, "/msg/mark_msgs_as_read", .{
        .conversationID = sg_conv,
        .seqs = &.{grp_push.seq},
    }, b.token);
    try expectNotify(&a, allocator, 2155, "GROUPRECEIPT 2155");

    // Late friend flow: 1203 to the target, then 1201 to the requester
    // and 1204 to BOTH sides on accept.
    const uid_d = try std.fmt.allocPrint(allocator, "zig_sdk_d_{s}", .{stamp});
    defer allocator.free(uid_d);
    var d = sdk.Client.init(allocator, io, host, api_port, ws_port);
    defer d.deinit();
    try d.register(uid_d, "test1234");
    try d.login(uid_d, "test1234");
    try d.connect();
    try postOk(allocator, io, api_port, "/friend/add_friend", .{
        .fromUserID = uid_a,
        .toUserID = uid_d,
        .reqMsg = "late friend",
    }, a.token);
    try expectNotify(&d, allocator, 1203, "FRIENDREQ 1203");
    try postOk(allocator, io, api_port, "/friend/add_friend_response", .{
        .fromUserID = uid_a,
        .toUserID = uid_d,
        .handleResult = 1,
    }, d.token);
    try expectNotify(&a, allocator, 1201, "FRIENDAPPROVED 1201");
    try expectNotify(&a, allocator, 1204, "FRIENDADDED 1204 (requester)");
    try expectNotify(&d, allocator, 1204, "FRIENDADDED 1204 (target)");

    // update_friends (remark/pin/ex) self-tip 1209 on the owner.
    try postOk(allocator, io, api_port, "/friend/update_friends", .{
        .ownerUserID = uid_a,
        .friendUserIDs = &.{uid_d},
        .remark = "dee",
    }, a.token);
    try expectNotify(&a, allocator, 1209, "FRIENDINFO 1209");

    // Remark self-tip (1206) on the owner.
    try postOk(allocator, io, api_port, "/friend/set_friend_remark", .{
        .ownerUserID = uid_a,
        .friendUserID = uid_b,
        .remark = "buddy",
    }, a.token);
    try expectNotify(&a, allocator, 1206, "REMARK 1206");

    // Conversation-change self-tip (1300) via set_conversations.
    const si_conv = try std.fmt.allocPrint(allocator, "si_{s}_{s}", .{ uid_a, uid_b });
    defer allocator.free(si_conv);
    try postOk(allocator, io, api_port, "/conversation/set_conversations", .{
        .ownerUserID = uid_a,
        .conversations = &.{.{ .conversationID = si_conv, .isPinned = true }},
    }, a.token);
    try expectNotify(&a, allocator, 1300, "CONVCHANGE 1300");

    // Message edit: A sends, B receives, A edits via HTTP — B's next push
    // carries the same serverMsgID with the edited content.
    const edit_text = try std.fmt.allocPrint(allocator, "edit me {s}", .{stamp});
    defer allocator.free(edit_text);
    var sent2 = try a.sendText(uid_b, edit_text);
    defer sent2.deinit(allocator);
    const first_push = (try b.recvPush()) orelse return error.NoPush;
    defer first_push.freeDecoded(allocator);
    if (!std.mem.eql(u8, first_push.server_msg_id, sent2.server_msg_id)) return error.PushServerMsgIDMismatch;
    const edited_json = try std.fmt.allocPrint(allocator, "{{\"content\":\"edited {s}\"}}", .{stamp});
    defer allocator.free(edited_json);
    try postOk(allocator, io, api_port, "/msg/modify_message", .{
        .conversationID = si_conv,
        .seq = first_push.seq,
        .userID = uid_a,
        .newContent = edited_json,
    }, a.token);
    const edited_push = (try b.recvPush()) orelse return error.NoPush;
    defer edited_push.freeDecoded(allocator);
    if (!std.mem.eql(u8, edited_push.server_msg_id, sent2.server_msg_id)) return error.EditPushServerMsgIDMismatch;
    if (!std.mem.eql(u8, edited_push.content, edited_json)) {
        std.debug.print("EDIT PUSH MISMATCH content={s} want={s}\n", .{ edited_push.content, edited_json });
        return error.EditPushContentMismatch;
    }
    std.debug.print("ZIG SDK EDITPUSH PASS (modified message re-pushed, seq={d})\n", .{edited_push.seq});

    // Third member C: invite (1509) then kick (1508) asserted on C.
    const uid_c = try std.fmt.allocPrint(allocator, "zig_sdk_c_{s}", .{stamp});
    defer allocator.free(uid_c);
    var c = sdk.Client.init(allocator, io, host, api_port, ws_port);
    defer c.deinit();
    try c.register(uid_c, "test1234");
    try c.login(uid_c, "test1234");
    try c.connect();
    try postOk(allocator, io, api_port, "/group/invite_user_to_group", .{
        .groupID = gid,
        .invitedUserIDs = &.{uid_c},
    }, a.token);
    try expectNotify(&c, allocator, 1509, "INVITED 1509");
    try postOk(allocator, io, api_port, "/group/kick_group", .{
        .groupID = gid,
        .kickedUserIDs = &.{uid_c},
    }, a.token);
    try expectNotify(&c, allocator, 1508, "KICKED 1508");

    // Dismiss: remaining members receive 1511.
    try postOk(allocator, io, api_port, "/group/dismiss_group", .{
        .groupID = gid,
    }, a.token);
    try expectNotify(&b, allocator, 1511, "DISMISS 1511");

    // Blacklist self-tips (1207/1208) land on the owner's own client.
    try postOk(allocator, io, api_port, "/friend/add_black", .{
        .ownerUserID = uid_a,
        .blockUserID = uid_b,
    }, a.token);
    try expectNotify(&a, allocator, 1207, "BLACKADD 1207");
    try postOk(allocator, io, api_port, "/friend/remove_black", .{
        .ownerUserID = uid_a,
        .blockUserID = uid_b,
    }, a.token);
    try expectNotify(&a, allocator, 1208, "BLACKDEL 1208");

    // Profile update self-tip (1303) for other-device sync.
    try postOk(allocator, io, api_port, "/user/update_user_info", .{
        .userID = uid_a,
        .nickname = "A Renamed",
    }, a.token);
    try expectNotify(&a, allocator, 1303, "USERINFO 1303");
    // Friends learn the profile change via 1210. (B is no longer A's
    // friend by now — the blacklist step removed the relation — so the
    // 1210 assertion lands on D, who is still a friend.)
    try expectNotify(&d, allocator, 1210, "FRIENDSUPDATED 1210");

    std.debug.print("ZIG SDK E2E PASS\n", .{});
}

/// Read notification pushes on `client` until one carries `want_ct`
/// (bounded skip budget for legitimately interleaved group tips).
fn expectNotify(client: *sdk.Client, allocator: std.mem.Allocator, want_ct: i32, label: []const u8) !void {
    var tries: usize = 0;
    while (tries < 16) : (tries += 1) {
        const note = (try client.recvNotificationPush()) orelse return error.NoNotificationPush;
        defer note.freeDecoded(allocator);
        if (note.content_type == want_ct) {
            std.debug.print("ZIG SDK NOTIFY {s} PASS (ct={d})\n", .{ label, want_ct });
            return;
        }
    }
    std.debug.print("ZIG SDK NOTIFY {s} FAIL (wanted ct={d})\n", .{ label, want_ct });
    return error.NotificationTypeMismatch;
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
