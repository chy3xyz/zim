//! Group notification tips (OpenIM system-notification content types).
//!
//! The group module persists application rows; the message module owns the
//! `n_*` notification conversations and the WebSocket push. To keep the module
//! graph acyclic (message already depends on group) the sender is injected as
//! a sink: `main.zig` wires it to `message.sendNotification`, tests wire a
//! recorder/no-op. With no sink wired every helper below is a no-op.
const std = @import("std");
const core = @import("core");

pub const ContentType = core.ContentType;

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

test "group notify: application content types" {
    try std.testing.expectEqual(@as(i16, 1503), @backingInt(ContentType.join_group_application));
    try std.testing.expectEqual(@as(i16, 1505), @backingInt(ContentType.group_application_accepted));
    try std.testing.expectEqual(@as(i16, 1506), @backingInt(ContentType.group_application_rejected));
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
