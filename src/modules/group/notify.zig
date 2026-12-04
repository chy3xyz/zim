//! Group notification tips (OpenIM system-notification content types).
//!
//! The group module persists application rows; the message module owns the
//! `n_*` notification conversations and the WebSocket push. To keep the module
//! graph acyclic (message already depends on group) the sender is injected as
//! a sink: `main.zig` wires it to `message.sendNotification`, tests wire a
//! recorder/no-op. With no sink wired every helper below is a no-op.
const std = @import("std");
const message_model = @import("../message/model.zig");
const model = @import("model.zig");

pub const ContentType = message_model.ContentType;

/// Same contract as `message.sendNotification`
/// (send_id, recv_id, group_id, content_type, content).
pub const Sink = *const fn ([]const u8, []const u8, []const u8, ContentType, []const u8) void;

var g_sink: ?Sink = null;

pub fn setSink(sink: ?Sink) void {
    g_sink = sink;
}

pub fn hasSink() bool {
    return g_sink != null;
}

/// Deliver one single-target tip. No-op when the application has not wired a
/// sender (unit tests, isolated module boots).
pub fn dispatch(send_id: []const u8, recv_id: []const u8, group_id: []const u8, content_type: ContentType, content: []const u8) void {
    const sink = g_sink orelse return;
    sink(send_id, recv_id, group_id, content_type, content);
}

/// Deliver the same tip to every recipient (one notification conversation
/// each — used for owner/admin fan-out).
pub fn dispatchToRecipients(recipients: []const []const u8, send_id: []const u8, group_id: []const u8, content_type: ContentType, content: []const u8) void {
    const sink = g_sink orelse return;
    for (recipients) |recv_id| sink(send_id, recv_id, group_id, content_type, content);
}

/// Group owner/admin roles (schema mirrors Go's role levels: 20 owner,
/// 60 admin, 100 ordinary member).
pub fn isAdminRole(role_level: i16) bool {
    return role_level == @backingInt(model.MemberRole.owner) or
        role_level == @backingInt(model.MemberRole.admin);
}

/// Owner/admin recipients for a join-application tip, excluding the applicant
/// (and anyone whose role is no longer administrative). Returned slices borrow
/// from `members`.
pub fn selectApplicationTipRecipients(
    allocator: std.mem.Allocator,
    members: []const model.GroupMember,
    applicant_user_id: []const u8,
) ![]const []const u8 {
    var recipients = std.ArrayList([]const u8).empty;
    defer recipients.deinit(allocator);
    for (members) |member| {
        if (std.mem.eql(u8, member.user_id, applicant_user_id)) continue;
        if (!isAdminRole(member.role_level)) continue;
        try recipients.append(allocator, member.user_id);
    }
    return recipients.toOwnedSlice(allocator);
}

/// Release a member list produced by `GroupPersistence` (every string field is
/// owned by the caller).
pub fn freeMembers(allocator: std.mem.Allocator, members: []model.GroupMember) void {
    for (members) |member| {
        allocator.free(member.group_id);
        allocator.free(member.user_id);
        allocator.free(member.nickname);
        allocator.free(member.face_url);
        allocator.free(member.inviter_user_id);
        allocator.free(member.operator_user_id);
        allocator.free(member.ex);
    }
    allocator.free(members);
}

/// ContentType 1503 (`GroupApplicationCreated`): a user applied to join.
/// `{"groupID":"<gid>","applicantUserID":"<uid>","reqMsg":"<msg>","handleResult":0}`
pub fn joinApplicationContent(
    allocator: std.mem.Allocator,
    group_id: []const u8,
    applicant_user_id: []const u8,
    req_msg: []const u8,
) ![]u8 {
    return std.json.Stringify.valueAlloc(allocator, .{
        .groupID = group_id,
        .applicantUserID = applicant_user_id,
        .reqMsg = req_msg,
        .handleResult = 0,
    }, .{});
}

/// ContentType 1505 (`GroupApplicationAccepted`, accepted=true) or 1506
/// (`GroupApplicationRejected`, accepted=false):
/// `{"groupID":"<gid>","userID":"<uid>","handleResult":1|0}`
pub fn applicationResultContent(
    allocator: std.mem.Allocator,
    group_id: []const u8,
    user_id: []const u8,
    accepted: bool,
) ![]u8 {
    return std.json.Stringify.valueAlloc(allocator, .{
        .groupID = group_id,
        .userID = user_id,
        .handleResult = if (accepted) @as(i64, 1) else @as(i64, 0),
    }, .{});
}

// ============================================================
// Contract tests
// ============================================================

fn testMember(user_id: []const u8, role_level: i16) model.GroupMember {
    return .{
        .group_id = "g1",
        .user_id = user_id,
        .nickname = "",
        .face_url = "",
        .app_manager_level = 0,
        .role_level = role_level,
        .join_time = 0,
        .join_source = 0,
        .inviter_user_id = "",
        .operator_user_id = "",
        .mute_end_time = 0,
        .ex = "",
        .updated_at = 0,
    };
}

test "group notify: application content types" {
    try std.testing.expectEqual(@as(i16, 1503), @backingInt(ContentType.join_group_application));
    try std.testing.expectEqual(@as(i16, 1505), @backingInt(ContentType.group_application_accepted));
    try std.testing.expectEqual(@as(i16, 1506), @backingInt(ContentType.group_application_rejected));
}

test "group notify: join application payload shape + reviewer selection" {
    const allocator = std.testing.allocator;

    // Owner + admin are recipients; ordinary members and the applicant are not,
    // even if the applicant currently holds an admin role.
    const members = [_]model.GroupMember{
        testMember("owner", @backingInt(model.MemberRole.owner)),
        testMember("admin", @backingInt(model.MemberRole.admin)),
        testMember("member", @backingInt(model.MemberRole.member)),
        testMember("applicant", @backingInt(model.MemberRole.admin)),
        testMember("nobody", 0),
    };
    try std.testing.expect(isAdminRole(@backingInt(model.MemberRole.owner)));
    try std.testing.expect(isAdminRole(@backingInt(model.MemberRole.admin)));
    try std.testing.expect(!isAdminRole(@backingInt(model.MemberRole.member)));
    try std.testing.expect(!isAdminRole(0));

    const recipients = try selectApplicationTipRecipients(allocator, &members, "applicant");
    defer allocator.free(recipients);
    try std.testing.expectEqual(@as(usize, 2), recipients.len);
    try std.testing.expectEqualStrings("owner", recipients[0]);
    try std.testing.expectEqualStrings("admin", recipients[1]);

    const content = try joinApplicationContent(allocator, "g1", "applicant", "please let me in \"now\"");
    defer allocator.free(content);
    const parsed = try std.json.parseFromSlice(std.json.Value, allocator, content, .{});
    defer parsed.deinit();
    const obj = parsed.value.object;
    try std.testing.expectEqualStrings("g1", obj.get("groupID").?.string);
    try std.testing.expectEqualStrings("applicant", obj.get("applicantUserID").?.string);
    try std.testing.expectEqualStrings("please let me in \"now\"", obj.get("reqMsg").?.string);
    try std.testing.expectEqual(@as(i64, 0), obj.get("handleResult").?.integer);
}

test "group notify: handled result payload shape (1505/1506)" {
    const allocator = std.testing.allocator;
    for ([_]bool{ true, false }) |accepted| {
        const content = try applicationResultContent(allocator, "g1", "u1", accepted);
        defer allocator.free(content);
        const parsed = try std.json.parseFromSlice(std.json.Value, allocator, content, .{});
        defer parsed.deinit();
        const obj = parsed.value.object;
        try std.testing.expectEqualStrings("g1", obj.get("groupID").?.string);
        try std.testing.expectEqualStrings("u1", obj.get("userID").?.string);
        try std.testing.expectEqual(if (accepted) @as(i64, 1) else @as(i64, 0), obj.get("handleResult").?.integer);
    }
}

test "group notify: no-op without a sink and fan-out with a fake sink" {
    const Recorder = struct {
        var calls: usize = 0;
        var last_send: []const u8 = "";
        var last_recv: []const u8 = "";
        var last_group: []const u8 = "";
        var last_ct: i16 = 0;
        var last_content: []const u8 = "";

        fn record(send_id: []const u8, recv_id: []const u8, group_id: []const u8, content_type: ContentType, content: []const u8) void {
            calls += 1;
            last_send = send_id;
            last_recv = recv_id;
            last_group = group_id;
            last_ct = @backingInt(content_type);
            last_content = content;
        }
    };

    setSink(null);
    try std.testing.expect(!hasSink());
    dispatch("u1", "admin", "", .join_group_application, "{}");
    try std.testing.expectEqual(@as(usize, 0), Recorder.calls);

    setSink(Recorder.record);
    defer setSink(null);
    try std.testing.expect(hasSink());

    const recipients = [_][]const u8{ "owner", "admin" };
    dispatchToRecipients(&recipients, "applicant", "", .join_group_application, "{\"groupID\":\"g1\"}");
    try std.testing.expectEqual(@as(usize, 2), Recorder.calls);
    try std.testing.expectEqualStrings("applicant", Recorder.last_send);
    try std.testing.expectEqualStrings("admin", Recorder.last_recv);
    try std.testing.expectEqualStrings("", Recorder.last_group);
    try std.testing.expectEqual(@as(i16, 1503), Recorder.last_ct);
    try std.testing.expectEqualStrings("{\"groupID\":\"g1\"}", Recorder.last_content);
}
