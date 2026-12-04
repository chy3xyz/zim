const std = @import("std");

pub const DayCount = struct {
    day: []const u8,
    count: i64,
};

/// Top active entity (user or group) by message count.
pub const TopEntity = struct {
    id: []const u8,
    name: []const u8,
    face_url: []const u8,
    count: i64,
};
const core = @import("core");

pub const SessionType = enum(i16) {
    single = 1,
    group = 2,
    notification = 3,
};

pub const ContentType = enum(i16) {
    text = 101,
    image = 102,
    audio = 103,
    video = 104,
    file = 105,
    at_text = 106,
    merge = 107,
    card = 108,
    location = 109,
    custom = 110,
    recall = 111,
    typing = 113,
    quote = 114,
    custom_face = 115,
    group_announcement = 116,
    group_call = 117,
    system_notification = 1000,
    // OpenIM system notification messages (Go constant notification range).
    friend_approved = 1201,
    friend_rejected = 1202,
    friend_request = 1203,
    friend_added = 1204,
    friend_deleted = 1205,
    friend_remark_set = 1206,
    black_added = 1207,
    black_deleted = 1208,
    friend_info_updated = 1209,
    friends_info_updated = 1210,
    conversation_change = 1300,
    user_info_updated = 1303,
    user_status_change = 1304,
    group_created = 1501,
    group_info_set = 1502,
    join_group_application = 1503,
    member_quit = 1504,
    group_application_accepted = 1505,
    group_application_rejected = 1506,
    group_owner_transferred = 1507,
    member_kicked = 1508,
    member_invited = 1509,
    member_enter = 1510,
    group_dismissed = 1511,
    group_member_muted = 1512,
    group_member_cancel_muted = 1513,
    group_muted = 1514,
    group_cancel_muted = 1515,
    group_member_info_set = 1516,
    group_member_set_admin = 1517,
    group_member_set_ordinary = 1518,
    burn_after_reading = 1701,
    business_notification = 2001,
    revoke_notification = 2101,
    group_has_read_receipt = 2155, // Go constant.GroupHasReadReceipt
    read_receipt = 2200, // Go constant.HasReadReceipt
};

pub const MessageOptions = struct {
    is_history: bool = true,
    is_persistent: bool = true,
    is_sender_sync: bool = true,
    is_offline_push: bool = true,
    is_unread_count: bool = true,
    is_not_notification: bool = false,
};

pub const Message = struct {
    msg_id: []const u8,
    conversation_id: []const u8,
    sender_id: []const u8,
    receiver_id: []const u8,
    group_id: []const u8,
    client_msg_id: []const u8,
    server_msg_id: []const u8,
    sender_platform_id: i16,
    sender_nickname: []const u8,
    sender_face_url: []const u8,
    session_type: SessionType,
    msg_from: i16,
    content_type: ContentType,
    content: []const u8,
    seq: i64,
    send_time: i64,
    create_time: i64,
    status: i16,
    is_read: bool,
    options: []const u8,
    offline_push: []const u8,
    at_user_id_list: []const u8,
    attached_info: []const u8,
    ex: []const u8,
    key_version: i16,
    is_revoke: bool,
    revoke_content: []const u8,
    is_edit: bool,
    edit_time: i64,
};

pub const GroupMessageReadResult = struct {
    read_num: i64,
    unread_num: i64,
};

/// One reader of a group message (client read-receipt detail row).
pub const GroupMessageReadMember = struct {
    user_id: []const u8,
    nickname: []const u8,
    face_url: []const u8,
    /// Read timestamp in milliseconds since the Unix epoch.
    read_time: i64,
};

/// Page of group message readers plus the receipt counters the client needs
/// to render `hasReadCount` / `unreadCount` without another round-trip.
pub const GroupMessageReadPage = struct {
    /// Total number of read rows for the message (not limited by the page).
    total: i64,
    has_read_count: i64,
    unread_count: i64,
    read_members: []GroupMessageReadMember,

    /// Frees every string plus the row slice. Safe to call from a request
    /// arena (production) and required under the testing allocator.
    pub fn deinit(self: *GroupMessageReadPage, allocator: std.mem.Allocator) void {
        for (self.read_members) |m| {
            allocator.free(m.user_id);
            allocator.free(m.nickname);
            allocator.free(m.face_url);
        }
        if (self.read_members.len > 0) allocator.free(self.read_members);
        self.read_members = &.{};
    }
};

pub const MessageSendInput = struct {
    send_id: []const u8,
    client_msg_id: ?[]const u8 = null,
    recv_id: []const u8 = "",
    group_id: []const u8 = "",
    sender_platform_id: i16 = 0,
    sender_nickname: []const u8 = "",
    sender_face_url: []const u8 = "",
    session_type: SessionType,
    msg_from: i16 = 100,
    content_type: ContentType,
    content: []const u8,
    options: MessageOptions = .{},
    offline_push: ?[]const u8 = null,
    at_user_id_list: ?[]const u8 = null,
    ex: ?[]const u8 = null,
};

/// Generate conversation ID aligned with OpenIM Go server
/// Single: "si_{sorted(send_id, recv_id)}"
/// Group:  "sg_{group_id}"
/// Notification single: "n_{sorted(send_id, recv_id)}"
/// Notification group: "n_{group_id}"
pub fn getConversationID(send_id: []const u8, recv_id: []const u8, group_id: []const u8, session_type: SessionType, is_notification: bool) ![]const u8 {
    const allocator = core.getAllocator();
    // Notification messages always use the `n_` namespace; `is_notification`
    // (OpenIM's isNotNotification option) is the legacy switch for the others.
    const notify = is_notification or session_type == .notification;
    if (group_id.len > 0 and (session_type == .group or session_type == .notification)) {
        return if (notify)
            try std.fmt.allocPrint(allocator, "n_{s}", .{group_id})
        else
            try std.fmt.allocPrint(allocator, "sg_{s}", .{group_id});
    }
    var ids = [_][]const u8{ send_id, recv_id };
    if (std.mem.order(u8, send_id, recv_id) == .gt) {
        ids[0] = recv_id;
        ids[1] = send_id;
    }
    return if (notify)
        try std.fmt.allocPrint(allocator, "n_{s}_{s}", .{ ids[0], ids[1] })
    else
        try std.fmt.allocPrint(allocator, "si_{s}_{s}", .{ ids[0], ids[1] });
}

/// Group ID embedded in a group conversation ID (`sg_<groupID>`), or null
/// when the conversation is not a group conversation.
pub fn groupIDFromConversationID(conversation_id: []const u8) ?[]const u8 {
    if (!std.mem.startsWith(u8, conversation_id, "sg_")) return null;
    const group_id = conversation_id[3..];
    if (group_id.len == 0) return null;
    return group_id;
}

/// Group read receipts (Go constant.GroupHasReadReceipt = 2155) are only
/// emitted when a read row was newly inserted for a group conversation —
/// repeated marks must not spam the group with duplicate tips.
pub fn shouldEmitGroupReadReceipt(conversation_id: []const u8, read_advanced: bool) bool {
    return read_advanced and groupIDFromConversationID(conversation_id) != null;
}

/// Payload of a group read receipt notification (contentType 2155):
/// `{"groupID":"<gid>","msgIDList":["<clientMsgID>"]}`.
pub fn groupReadReceiptContent(allocator: std.mem.Allocator, group_id: []const u8, msg_ids: []const []const u8) ![]u8 {
    return std.json.Stringify.valueAlloc(allocator, .{
        .groupID = group_id,
        .msgIDList = msg_ids,
    }, .{});
}

// ============================================================
// Contract tests — group read receipt (contentType 2155)
// ============================================================

test "message model: group read receipt content type and payload" {
    const allocator = std.testing.allocator;

    try std.testing.expectEqual(@as(i16, 2155), @backingInt(ContentType.group_has_read_receipt));

    // Conversation ID → group ID.
    try std.testing.expectEqualStrings("g1", groupIDFromConversationID("sg_g1").?);
    try std.testing.expect(groupIDFromConversationID("si_u1_u2") == null);
    try std.testing.expect(groupIDFromConversationID("sg_") == null);

    // Duplicate-read gating: only a newly inserted row in a group conversation.
    try std.testing.expect(shouldEmitGroupReadReceipt("sg_g1", true));
    try std.testing.expect(!shouldEmitGroupReadReceipt("sg_g1", false));
    try std.testing.expect(!shouldEmitGroupReadReceipt("si_u1_u2", true));

    // Wire shape: {"groupID":"g1","msgIDList":["c1"]}
    const ids = [_][]const u8{"c1"};
    const content = try groupReadReceiptContent(allocator, "g1", &ids);
    defer allocator.free(content);
    const parsed = try std.json.parseFromSlice(std.json.Value, allocator, content, .{});
    defer parsed.deinit();
    const obj = parsed.value.object;
    try std.testing.expectEqualStrings("g1", obj.get("groupID").?.string);
    const list = obj.get("msgIDList").?.array;
    try std.testing.expectEqual(@as(usize, 1), list.items.len);
    try std.testing.expectEqualStrings("c1", list.items[0].string);

    // Client-provided IDs are arbitrary bytes: JSON escaping must hold.
    const weird = [_][]const u8{"c\"1\\2"};
    const escaped = try groupReadReceiptContent(allocator, "g\"1", &weird);
    defer allocator.free(escaped);
    const parsed_escaped = try std.json.parseFromSlice(std.json.Value, allocator, escaped, .{});
    defer parsed_escaped.deinit();
    try std.testing.expectEqualStrings("g\"1", parsed_escaped.value.object.get("groupID").?.string);
    try std.testing.expectEqualStrings("c\"1\\2", parsed_escaped.value.object.get("msgIDList").?.array.items[0].string);
}
