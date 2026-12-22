//! Shared webhook helpers: After-callback naming and generic Before hooks.
//! Kept standalone so service/persistence modules can call it without creating
//! a dependency cycle through the third module root.

const std = @import("std");
const zmodu = @import("zmodu");
const core = @import("core");
const config_mod = @import("../../config/api.zig");

fn payloadSessionType(payload: []const u8) i64 {
    const allocator = core.getAllocator();
    const parsed = std.json.parseFromSlice(std.json.Value, allocator, payload, .{}) catch return 1;
    defer parsed.deinit();
    if (parsed.value != .object) return 1;
    const v = parsed.value.object.get("session_type") orelse return 1;
    return switch (v) {
        .integer => |i| i,
        .float => |f| @as(i64, @intFromFloat(f)),
        else => 1,
    };
}

/// External callback name for an internal EventBus event.
pub fn afterEventName(event: core.Event) []const u8 {
    return switch (event.type) {
        .user_created => "after_user_register",
        .user_updated => "after_update_user_info",
        .user_deleted => "after_delete_user",
        .user_online => "after_user_online",
        .user_offline => "after_user_offline",
        .conversation_created, .conversation_updated => "after_set_conversations",
        .conversation_deleted => "after_delete_conversation",
        .message_sent => if (payloadSessionType(event.payload) == 2) "after_send_group_msg" else "after_send_single_msg",
        .message_received => "after_receive_msg",
        .message_recalled => "after_revoke_msg",
        .message_modified => "after_modify_msg",
        .message_deleted => "after_delete_msg",
        .group_created => "after_create_group",
        .group_updated => "after_set_group_info",
        .group_deleted => "after_dismiss_group",
        .group_member_joined => "after_join_group",
        .group_member_left => "after_quit_group",
        .group_member_role_changed => "after_set_group_member_info",
        .group_member_muted => "after_mute_group_member",
        .friend_requested => "friend_application",
        .friend_accepted => "after_add_friend",
        .friend_declined => "after_refuse_friend",
        .friend_deleted => "after_delete_friend",
        .black_added => "after_add_black",
        .black_removed => "after_remove_black",
        .friend_remark_set => "after_set_friend_remark",
        .friend_info_updated => "after_update_friend_info",
        .group_muted => "after_mute_group",
        .group_member_info_changed => "after_set_group_member_info",
    };
}

/// Synchronous generic Before hook. Network/HTTP failures allow the operation
/// (availability over moderation); a JSON errCode != 0 rejects it.
pub fn callBefore(event_type: []const u8, payload: []const u8) !void {
    const cfg = config_mod.getConfig().webhook;
    if (!cfg.enabled or cfg.before_url.len == 0) return;

    const allocator = core.getAllocator();
    const body = try std.fmt.allocPrint(allocator, "{{\"eventType\":\"{s}\",\"payload\":{s}}}", .{ event_type, payload });
    defer allocator.free(body);

    var client = zmodu.http.HttpClient.init(allocator, core.getIo(), 1, cfg.before_timeout_ms);
    defer client.deinit();
    var req = zmodu.http.HttpClient.HttpRequest.init(allocator, "POST", cfg.before_url);
    defer req.deinit();
    try req.setHeader("Content-Type", "application/json");
    if (cfg.secret.len > 0) try req.setHeader("X-Webhook-Secret", cfg.secret);
    try req.setBody(body);

    var resp = client.request(req) catch |err| {
        core.logJson(.{ .event = "webhook_before_unreachable", .callback = event_type, .err = @errorName(err) });
        return;
    };
    defer resp.deinit();
    if (!resp.isSuccess()) {
        core.logJson(.{ .event = "webhook_before_http_error", .callback = event_type, .status = resp.status_code });
        return;
    }

    const parsed = std.json.parseFromSlice(std.json.Value, allocator, resp.body, .{}) catch {
        core.logJson(.{ .event = "webhook_before_bad_response", .callback = event_type });
        return;
    };
    defer parsed.deinit();
    if (parsed.value != .object) return;
    const code_val = parsed.value.object.get("errCode") orelse return;
    const code: i64 = switch (code_val) {
        .integer => |i| i,
        .float => |f| @as(i64, @intFromFloat(f)),
        else => 0,
    };
    if (code != 0) {
        core.logJson(.{ .event = "webhook_before_reject", .callback = event_type, .code = code });
        return error.WebhookRejected;
    }
}
