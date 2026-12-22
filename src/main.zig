const std = @import("std");
const zmodu = @import("zmodu");

/// App-root panic hook (zmodu v0.43.21 harden checklist): stack traces include
/// the active HTTP METHOD /path when a panic happens in a request.
pub const panic = zmodu.panicHook;
const sdkws = @import("sdkws");
const core = @import("core");

// Module imports
const config = @import("modules/config/api.zig");
const db_postgres = @import("modules/db_postgres/service.zig");
const user = @import("modules/user/api.zig");
const admin = @import("modules/admin/service.zig");
const bot = @import("modules/bot/service.zig");
const conversation = @import("modules/conversation/api.zig");
const message = @import("modules/message/api.zig");
const group = @import("modules/group/api.zig");
const friend = @import("modules/friend/api.zig");
const push = @import("modules/push/api.zig");
const ws_module = @import("modules/websocket/api.zig");
const ws_fanout = @import("modules/ws_fanout/api.zig");
const gateway = @import("modules/gateway/api.zig");
const third = @import("modules/third/api.zig");
const crontask = @import("modules/crontask/api.zig");

// Module definitions (zmodu modulith metadata + lifecycle)
const config_mod = @import("modules/config/module.zig");
const event_bus_mod = @import("modules/event_bus/module.zig");
const db_postgres_mod = @import("modules/db_postgres/module.zig");
const user_mod = @import("modules/user/module.zig");
const auth_mod = @import("modules/auth/module.zig");
const admin_mod = @import("modules/admin/module.zig");
const bot_mod = @import("modules/bot/module.zig");
const conversation_mod = @import("modules/conversation/module.zig");
const message_mod = @import("modules/message/module.zig");
const group_mod = @import("modules/group/module.zig");
const friend_mod = @import("modules/friend/module.zig");
const queue_mod = @import("modules/queue/module.zig");
const push_mod = @import("modules/push/module.zig");
const ws_module_mod = @import("modules/websocket/module.zig");
const ws_fanout_mod = @import("modules/ws_fanout/module.zig");
const gateway_mod = @import("modules/gateway/module.zig");
const office_mod = @import("modules/office/module.zig");
const organization_mod = @import("modules/organization/module.zig");
const third_mod = @import("modules/third/module.zig");
const crontask_mod = @import("modules/crontask/module.zig");

// Event handler functions (using core.Event for zmodu-native TypedEventBus)
fn onUserCreated(ev: core.Event) void {
    core.logInfo("[EventBus] User created: {s}", .{ev.payload});
}

fn onUserOnline(ev: core.Event) void {
    core.logInfo("[EventBus] User online: {s}", .{ev.payload});
    const allocator = core.getAllocator();
    const parsed = std.json.parseFromSlice(std.json.Value, allocator, ev.payload, .{}) catch return;
    defer parsed.deinit();
    const root = parsed.value.object;
    const user_id = if (root.get("user_id")) |v| v.string else "";
    const platform_id: i32 = if (root.get("platform_id")) |v| switch (v) {
        .integer => |i| @intCast(i),
        .float => |f| @intFromFloat(f),
        else => 0,
    } else 0;
    if (user_id.len > 0) {
        third.webhook.callBefore("before_online_push", ev.payload) catch return;
        ws_module.pushOnlineStatusChange(user_id, true, platform_id);
    }
}

fn onUserOffline(ev: core.Event) void {
    core.logInfo("[EventBus] User offline: {s}", .{ev.payload});
    const allocator = core.getAllocator();
    const parsed = std.json.parseFromSlice(std.json.Value, allocator, ev.payload, .{}) catch return;
    defer parsed.deinit();
    const root = parsed.value.object;
    const user_id = if (root.get("user_id")) |v| v.string else "";
    if (user_id.len > 0) {
        third.webhook.callBefore("before_offline_push", ev.payload) catch return;
        ws_module.pushOnlineStatusChange(user_id, false, 0);
    }
}

fn onMessageSent(ev: core.Event) void {
    // Hot path: no per-message log here (HTTP access log + push metrics cover it).
    const allocator = core.getAllocator();

    const parsed = std.json.parseFromSlice(std.json.Value, allocator, ev.payload, .{}) catch {
        push.onMessageSent(ev);
        return;
    };
    defer parsed.deinit();

    const root = parsed.value.object;
    const conversation_id = if (root.get("conversation_id")) |v| v.string else "";
    const sender_id = if (root.get("sender_id")) |v| v.string else "";
    const receiver_id = if (root.get("receiver_id")) |v| v.string else "";
    const group_id = if (root.get("group_id")) |v| v.string else "";
    const content = if (root.get("content")) |v| v.string else "";
    const server_msg_id = if (root.get("server_msg_id")) |v| v.string else "";
    const client_msg_id = if (root.get("client_msg_id")) |v| v.string else "";
    const seq = if (root.get("seq")) |v| switch (v) {
        .integer => |i| i,
        .float => |f| @as(i64, @intFromFloat(f)),
        else => 0,
    } else 0;
    const send_time = if (root.get("send_time")) |v| switch (v) {
        .integer => |i| i,
        .float => |f| @as(i64, @intFromFloat(f)),
        else => 0,
    } else 0;
    const content_type = if (root.get("content_type")) |v| switch (v) {
        .integer => |i| @as(i32, @intCast(i)),
        .float => |f| @as(i32, @intFromFloat(f)),
        else => 101,
    } else 101;
    const session_type = if (root.get("session_type")) |v| switch (v) {
        .integer => |i| @as(i32, @intCast(i)),
        .float => |f| @as(i32, @intFromFloat(f)),
        else => 1,
    } else 1;

    const msg_data = sdkws.MsgData{
        .send_id = sender_id,
        .recv_id = receiver_id,
        .group_id = group_id,
        .server_msg_id = server_msg_id,
        .client_msg_id = client_msg_id,
        .content = content,
        .seq = seq,
        .send_time = send_time,
        .content_type = content_type,
        .session_type = session_type,
    };

    switch (session_type) {
        1 => { // Single chat
            if (!std.mem.eql(u8, receiver_id, "")) {
                if (ws_module.hasLocalClient(receiver_id)) {
                    ws_module.pushMsgProtobuf(receiver_id, conversation_id, msg_data);
                } else if (ws_fanout.isEnabled()) {
                    // Receiver may be connected to another replica.
                    ws_fanout.publishMessage(conversation_id, server_msg_id, &.{receiver_id}, msg_data);
                }
            }
        },
        2 => { // Group chat
            const member_ids = group.getMemberIds(group_id) catch |e| {
                core.logWarn("Failed to get group members for push: {s}", .{@errorName(e)});
                return;
            };
            defer {
                for (member_ids) |uid| allocator.free(uid);
                allocator.free(member_ids);
            }
            var remote = std.ArrayList([]const u8).empty;
            defer remote.deinit(allocator);
            for (member_ids) |member_id| {
                if (std.mem.eql(u8, member_id, sender_id)) continue;
                if (ws_module.hasLocalClient(member_id)) {
                    ws_module.pushMsgProtobuf(member_id, conversation_id, msg_data);
                } else if (ws_fanout.isEnabled()) {
                    remote.append(allocator, member_id) catch {};
                }
            }
            if (ws_fanout.isEnabled() and remote.items.len > 0) {
                ws_fanout.publishMessage(conversation_id, server_msg_id, remote.items, msg_data);
            }
        },
        3 => { // System notification (friend/group tips, revoke notices)
            if (group_id.len > 0) {
                const member_ids = group.getMemberIds(group_id) catch |e| {
                    core.logWarn("Failed to get group members for notification push: {s}", .{@errorName(e)});
                    return;
                };
                defer {
                    for (member_ids) |uid| allocator.free(uid);
                    allocator.free(member_ids);
                }
                var remote = std.ArrayList([]const u8).empty;
                defer remote.deinit(allocator);
                for (member_ids) |member_id| {
                    if (ws_module.hasLocalClient(member_id)) {
                        ws_module.pushNotificationProtobuf(member_id, conversation_id, msg_data);
                    } else if (ws_fanout.isEnabled()) {
                        remote.append(allocator, member_id) catch {};
                    }
                }
                // Explicit non-member receiver (kicked/quit/dismissed tip):
                // delivery targets members ∪ {receiver_id}, mirroring the
                // conversation-sync recipient set in message/service.zig.
                if (receiver_id.len > 0) {
                    var is_member = false;
                    for (member_ids) |member_id| {
                        if (std.mem.eql(u8, member_id, receiver_id)) {
                            is_member = true;
                            break;
                        }
                    }
                    if (!is_member) {
                        if (ws_module.hasLocalClient(receiver_id)) {
                            ws_module.pushNotificationProtobuf(receiver_id, conversation_id, msg_data);
                        } else if (ws_fanout.isEnabled()) {
                            remote.append(allocator, receiver_id) catch {};
                        }
                    }
                }
                if (ws_fanout.isEnabled() and remote.items.len > 0) {
                    ws_fanout.publishNotification(conversation_id, server_msg_id, remote.items, msg_data);
                }
            } else if (receiver_id.len > 0) {
                if (ws_module.hasLocalClient(receiver_id)) {
                    ws_module.pushNotificationProtobuf(receiver_id, conversation_id, msg_data);
                } else if (ws_fanout.isEnabled()) {
                    ws_fanout.publishNotification(conversation_id, server_msg_id, &.{receiver_id}, msg_data);
                }
            }
        },
        else => {},
    }

    push.onMessageSent(ev);
}

/// Every EventBus event is exposed as an external After callback when webhook
/// delivery is enabled. A generic mapper keeps the matrix complete as events
/// are added instead of hand-wiring one subscription per callback.
fn onWebhookAfter(ev: core.Event) void {
    const cfg = config.getConfig().webhook;
    if (!cfg.enabled or cfg.url.len == 0) return;

    const allocator = core.getAllocator();
    var owned_payload: ?[]u8 = null;
    defer if (owned_payload) |p| allocator.free(p);

    var payload = ev.payload;
    if (std.json.parseFromSlice(std.json.Value, allocator, ev.payload, .{})) |parsed| {
        parsed.deinit();
    } else |_| {
        owned_payload = std.json.Stringify.valueAlloc(allocator, ev.payload, .{}) catch return;
        payload = owned_payload.?;
    }

    third.queueWebhookEvent(third.webhook.afterEventName(ev), payload) catch |e| {
        core.logWarn("[Webhook] Failed to queue {s}: {s}", .{ third.webhook.afterEventName(ev), @errorName(e) });
    };
}

fn onMessageRecalled(ev: core.Event) void {
    core.logInfo("[EventBus] Message recalled: {s}", .{ev.payload});
    const allocator = core.getAllocator();
    const parsed = std.json.parseFromSlice(std.json.Value, allocator, ev.payload, .{}) catch {
        push.onMessageRecalled(ev);
        return;
    };
    defer parsed.deinit();

    const root = parsed.value.object;
    const conversation_id = if (root.get("conversation_id")) |v| v.string else "";
    const seq = if (root.get("seq")) |v| switch (v) {
        .integer => |i| i,
        .float => |f| @as(i64, @intFromFloat(f)),
        else => 0,
    } else 0;

    const recall_json = std.fmt.allocPrint(allocator, "{{\"reqIdentifier\":2001,\"errCode\":0,\"errMsg\":\"\",\"data\":\"{{\\\"conversationID\\\":\\\"{s}\\\",\\\"seq\\\":{d},\\\"isRecall\\\":true}}\"}}", .{ conversation_id, seq }) catch return;
    defer allocator.free(recall_json);
    ws_module.broadcast(recall_json);

    // OpenIM revoke notification (2101): the official client shows the
    // "message recalled" tip from `notificationMsgs`, not from the legacy
    // JSON frame above (kept for the local zim_sdk).
    const recall_msg = db_postgres.getClient().queryParams(
        "SELECT sender_id, receiver_id, group_id, client_msg_id, server_msg_id FROM messages WHERE conversation_id = $1 AND seq = $2 LIMIT 1",
        &.{ .{ .string = conversation_id }, .{ .int = seq } },
    ) catch null;
    if (recall_msg) |result| {
        defer {
            for (result.rows) |row| {
                for (row) |cell| allocator.free(cell);
                allocator.free(row);
            }
            allocator.free(result.rows);
        }
        if (result.rows.len > 0 and result.rows[0].len >= 5) {
            const row = result.rows[0];
            const revoker = if (root.get("user_id")) |v| switch (v) {
                .string => |x| x,
                else => "",
            } else "";
            const content = std.json.Stringify.valueAlloc(allocator, .{
                .clientMsgID = row[3],
                .serverMsgID = row[4],
                .revokeTime = core.unixNowMillis(),
                .adminRevoke = false,
            }, .{}) catch null;
            if (content) |c| {
                defer allocator.free(c);
                if (row[2].len > 0) {
                    sendTip(row[0], "", row[2], .revoke_notification, c);
                } else {
                    const target = if (std.mem.eql(u8, revoker, row[0])) row[1] else row[0];
                    sendTip(revoker, target, "", .revoke_notification, c);
                }
            }
        }
    }

    push.onMessageRecalled(ev);
}

fn onMessageDeleted(ev: core.Event) void {
    core.logInfo("[EventBus] Message deleted: {s}", .{ev.payload});
}

fn payloadField(obj: std.json.ObjectMap, name: []const u8) []const u8 {
    const v = obj.get(name) orelse return "";
    return switch (v) {
        .string => |s| s,
        else => "",
    };
}

fn sendTip(send_id: []const u8, recv_id: []const u8, group_id: []const u8, content_type: message.ContentType, content: []const u8) void {
    if (message.sendNotification(send_id, recv_id, group_id, content_type, content)) |notif_msg| {
        const allocator = core.getAllocator();
        message.freeMessage(allocator, notif_msg);
    } else |e| {
        core.logWarn("[Notification] send failed ({s}): {s}", .{ @tagName(content_type), @errorName(e) });
    }
}

fn onGroupCreated(ev: core.Event) void {
    core.logInfo("[EventBus] Group created: {s}", .{ev.payload});
    const allocator = core.getAllocator();
    var parsed = std.json.parseFromSlice(std.json.Value, allocator, ev.payload, .{}) catch return;
    defer parsed.deinit();
    const obj = parsed.value.object;
    const gid = payloadField(obj, "group_id");
    if (gid.len == 0) return;
    const content = std.json.Stringify.valueAlloc(allocator, .{
        .groupID = gid,
        .groupName = payloadField(obj, "name"),
        .creatorUserID = payloadField(obj, "creator"),
        .notification = "group created",
    }, .{}) catch return;
    defer allocator.free(content);
    sendTip(payloadField(obj, "creator"), "", gid, .group_created, content);
}

fn onGroupMemberJoined(ev: core.Event) void {
    core.logInfo("[EventBus] Group member joined: {s}", .{ev.payload});
    const allocator = core.getAllocator();
    var parsed = std.json.parseFromSlice(std.json.Value, allocator, ev.payload, .{}) catch return;
    defer parsed.deinit();
    const obj = parsed.value.object;
    const gid = payloadField(obj, "group_id");
    const uid = payloadField(obj, "user_id");
    if (gid.len == 0 or uid.len == 0) return;
    const content = std.json.Stringify.valueAlloc(allocator, .{
        .groupID = gid,
        .invitedUserIDList = [_][]const u8{uid},
    }, .{}) catch return;
    defer allocator.free(content);
    sendTip(uid, "", gid, .member_invited, content);
}

fn onGroupMemberLeft(ev: core.Event) void {
    core.logInfo("[EventBus] Group member left: {s}", .{ev.payload});
    const allocator = core.getAllocator();
    var parsed = std.json.parseFromSlice(std.json.Value, allocator, ev.payload, .{}) catch return;
    defer parsed.deinit();
    const obj = parsed.value.object;
    const gid = payloadField(obj, "group_id");
    const uid = payloadField(obj, "user_id");
    if (gid.len == 0 or uid.len == 0) return;
    // Kicked members get the dedicated 1508 tip (kickedUserIDList shape the
    // client switch reads); plain quits keep the 1504 quitUserID shape.
    const kicked = if (obj.get("kicked")) |v| switch (v) {
        .bool => |b| b,
        else => false,
    } else false;
    if (kicked) {
        const content = std.json.Stringify.valueAlloc(allocator, .{
            .groupID = gid,
            .kickedUserIDList = [_][]const u8{uid},
        }, .{}) catch return;
        defer allocator.free(content);
        // recv=uid: the kicked user is no longer a member, so the tip
        // must name them explicitly to reach their n_<group> box.
        sendTip(uid, uid, gid, .member_kicked, content);
    } else {
        const content = std.json.Stringify.valueAlloc(allocator, .{
            .groupID = gid,
            .quitUserID = uid,
        }, .{}) catch return;
        defer allocator.free(content);
        sendTip(uid, uid, gid, .member_quit, content);
    }
}

fn onGroupMemberRoleChanged(ev: core.Event) void {
    core.logInfo("[EventBus] Group member role changed: {s}", .{ev.payload});
    const allocator = core.getAllocator();
    var parsed = std.json.parseFromSlice(std.json.Value, allocator, ev.payload, .{}) catch return;
    defer parsed.deinit();
    const obj = parsed.value.object;
    const gid = payloadField(obj, "group_id");
    const uid = payloadField(obj, "user_id");
    if (gid.len == 0 or uid.len == 0) return;
    const role: i64 = if (obj.get("role")) |v| switch (v) {
        .integer => |i| i,
        else => 0,
    } else 0;
    const content = std.json.Stringify.valueAlloc(allocator, .{
        .groupID = gid,
        .userID = uid,
    }, .{}) catch return;
    defer allocator.free(content);
    const ct: message.ContentType = switch (role) {
        2 => .group_owner_transferred,
        1 => .group_member_set_admin,
        else => .group_member_set_ordinary,
    };
    sendTip(uid, "", gid, ct, content);
}

fn onGroupUpdated(ev: core.Event) void {
    core.logInfo("[EventBus] Group updated: {s}", .{ev.payload});
    const allocator = core.getAllocator();
    var parsed = std.json.parseFromSlice(std.json.Value, allocator, ev.payload, .{}) catch return;
    defer parsed.deinit();
    const gid = payloadField(parsed.value.object, "group_id");
    if (gid.len == 0) return;
    const content = std.json.Stringify.valueAlloc(allocator, .{ .groupID = gid }, .{}) catch return;
    defer allocator.free(content);
    sendTip("", "", gid, .group_info_set, content);
}

fn onGroupMemberMuted(ev: core.Event) void {
    core.logInfo("[EventBus] Group member mute: {s}", .{ev.payload});
    const allocator = core.getAllocator();
    var parsed = std.json.parseFromSlice(std.json.Value, allocator, ev.payload, .{}) catch return;
    defer parsed.deinit();
    const obj = parsed.value.object;
    const gid = payloadField(obj, "group_id");
    const uid = payloadField(obj, "user_id");
    if (gid.len == 0 or uid.len == 0) return;
    const muted = if (obj.get("muted")) |v| switch (v) {
        .bool => |b| b,
        else => false,
    } else false;
    const content = std.json.Stringify.valueAlloc(allocator, .{ .groupID = gid, .userID = uid }, .{}) catch return;
    defer allocator.free(content);
    sendTip(uid, "", gid, if (muted) .group_member_muted else .group_member_cancel_muted, content);
}

fn onFriendRequested(ev: core.Event) void {
    core.logInfo("[EventBus] Friend requested: {s}", .{ev.payload});
    const allocator = core.getAllocator();
    var parsed = std.json.parseFromSlice(std.json.Value, allocator, ev.payload, .{}) catch return;
    defer parsed.deinit();
    const obj = parsed.value.object;
    const from = payloadField(obj, "from");
    const to = payloadField(obj, "to");
    if (from.len == 0 or to.len == 0) return;
    const content = std.json.Stringify.valueAlloc(allocator, .{
        .fromUserID = from,
        .toUserID = to,
        .reqMsg = "",
        .handleResult = 0,
    }, .{}) catch return;
    defer allocator.free(content);
    sendTip(from, to, "", .friend_request, content);
}

fn onFriendAccepted(ev: core.Event) void {
    core.logInfo("[EventBus] Friend accepted: {s}", .{ev.payload});
    friendResultTip(ev, .friend_approved, 1);
    // 1204 FriendAdded goes to BOTH parties (the client fires its
    // friendAdded listener on it); 1201 above covers the applicant's
    // application-approved tip. Tips are sequential inserts, so each
    // side's queue sees its own 1204 exactly once.
    const allocator = core.getAllocator();
    var parsed = std.json.parseFromSlice(std.json.Value, allocator, ev.payload, .{}) catch return;
    defer parsed.deinit();
    const obj = parsed.value.object;
    const from = payloadField(obj, "from");
    const to = payloadField(obj, "to");
    if (from.len == 0 or to.len == 0) return;
    const c1 = std.json.Stringify.valueAlloc(allocator, .{
        .fromUserID = from,
        .toUserID = to,
        .ownerUserID = from,
        .friendUserID = to,
    }, .{}) catch return;
    defer allocator.free(c1);
    sendTip(from, to, "", .friend_added, c1);
    const c2 = std.json.Stringify.valueAlloc(allocator, .{
        .fromUserID = from,
        .toUserID = to,
        .ownerUserID = to,
        .friendUserID = from,
    }, .{}) catch return;
    defer allocator.free(c2);
    sendTip(to, from, "", .friend_added, c2);
}

fn onFriendDeclined(ev: core.Event) void {
    core.logInfo("[EventBus] Friend declined: {s}", .{ev.payload});
    friendResultTip(ev, .friend_rejected, 0);
}

fn friendResultTip(ev: core.Event, content_type: message.ContentType, handle_result: i64) void {
    const allocator = core.getAllocator();
    var parsed = std.json.parseFromSlice(std.json.Value, allocator, ev.payload, .{}) catch return;
    defer parsed.deinit();
    const obj = parsed.value.object;
    const from = payloadField(obj, "from");
    const to = payloadField(obj, "to");
    if (from.len == 0 or to.len == 0) return;
    const content = std.json.Stringify.valueAlloc(allocator, .{
        .fromUserID = from,
        .toUserID = to,
        .handleResult = handle_result,
    }, .{}) catch return;
    defer allocator.free(content);
    // The requester (`from`) learns the result.
    sendTip(to, from, "", content_type, content);
}

fn onFriendDeleted(ev: core.Event) void {
    core.logInfo("[EventBus] Friend deleted: {s}", .{ev.payload});
    const allocator = core.getAllocator();
    var parsed = std.json.parseFromSlice(std.json.Value, allocator, ev.payload, .{}) catch return;
    defer parsed.deinit();
    const obj = parsed.value.object;
    const owner = payloadField(obj, "owner");
    const friend_id = payloadField(obj, "friend");
    if (owner.len == 0 or friend_id.len == 0) return;
    const content = std.json.Stringify.valueAlloc(allocator, .{
        .ownerUserID = owner,
        .friendUserID = friend_id,
    }, .{}) catch return;
    defer allocator.free(content);
    sendTip(owner, friend_id, "", .friend_deleted, content);
}

fn onBlackAdded(ev: core.Event) void {
    core.logInfo("[EventBus] User blacklisted: {s}", .{ev.payload});
    blackTip(ev, .black_added);
}

fn onBlackRemoved(ev: core.Event) void {
    core.logInfo("[EventBus] User removed from blacklist: {s}", .{ev.payload});
    blackTip(ev, .black_deleted);
}

/// Blacklist tips are delivered to the OWNER (self-tip): the client's
/// 1207/1208 handler mirrors the entry into its local blacks table keyed
/// by its own user id, so the tip must land on the actor's devices.
fn blackTip(ev: core.Event, content_type: message.ContentType) void {
    const allocator = core.getAllocator();
    var parsed = std.json.parseFromSlice(std.json.Value, allocator, ev.payload, .{}) catch return;
    defer parsed.deinit();
    const obj = parsed.value.object;
    const owner = payloadField(obj, "owner");
    const block = payloadField(obj, "block");
    if (owner.len == 0 or block.len == 0) return;
    const content = std.json.Stringify.valueAlloc(allocator, .{
        .ownerUserID = owner,
        .friendUserID = block,
        .blockUserID = block,
    }, .{}) catch return;
    defer allocator.free(content);
    sendTip(owner, owner, "", content_type, content);
}

fn onUserUpdated(ev: core.Event) void {
    core.logInfo("[EventBus] User updated: {s}", .{ev.payload});
    const allocator = core.getAllocator();
    var parsed = std.json.parseFromSlice(std.json.Value, allocator, ev.payload, .{}) catch return;
    defer parsed.deinit();
    const user_id = payloadField(parsed.value.object, "user_id");
    if (user_id.len == 0) return;
    const content = std.json.Stringify.valueAlloc(allocator, .{ .userID = user_id }, .{}) catch return;
    defer allocator.free(content);
    sendTip(user_id, user_id, "", .user_info_updated, content);
    // 1210 FriendsInfoUpdated: every friend's client refreshes its cached
    // profile for this user. (1303 above is the self multi-device tip.)
    const friends = friend.getFriends(user_id) catch return;
    defer {
        for (friends) |f| {
            allocator.free(f.owner_user_id);
            allocator.free(f.friend_user_id);
            allocator.free(f.nickname);
            allocator.free(f.face_url);
            allocator.free(f.remark);
            allocator.free(f.operator_user_id);
            allocator.free(f.ex);
        }
        allocator.free(friends);
    }
    for (friends) |f| {
        sendTip(user_id, f.friend_user_id, "", .friends_info_updated, content);
    }
}

fn onFriendInfoUpdated(ev: core.Event) void {
    core.logInfo("[EventBus] Friend info updated: {s}", .{ev.payload});
    const allocator = core.getAllocator();
    var parsed = std.json.parseFromSlice(std.json.Value, allocator, ev.payload, .{}) catch return;
    defer parsed.deinit();
    const obj = parsed.value.object;
    const owner = payloadField(obj, "owner");
    const friend_id = payloadField(obj, "friend");
    if (owner.len == 0 or friend_id.len == 0) return;
    const content = std.json.Stringify.valueAlloc(allocator, .{
        .ownerUserID = owner,
        .friendUserID = friend_id,
    }, .{}) catch return;
    defer allocator.free(content);
    sendTip(owner, owner, "", .friend_info_updated, content);
}

/// Message edit (message_modified): re-push the edited MsgData to the
/// conversation so online clients upsert it by clientMsgID instead of
/// waiting for the next pull (the row keeps its seq; only content and
/// edit_time changed). Sender included for multi-device sync.
fn onMessageModified(ev: core.Event) void {
    core.logInfo("[EventBus] Message modified: {s}", .{ev.payload});
    const allocator = core.getAllocator();
    var parsed = std.json.parseFromSlice(std.json.Value, allocator, ev.payload, .{}) catch return;
    defer parsed.deinit();
    const obj = parsed.value.object;
    const conversation_id = payloadField(obj, "conversation_id");
    const seq: i64 = if (obj.get("seq")) |v| switch (v) {
        .integer => |i| i,
        .float => |f| @as(i64, @intFromFloat(f)),
        else => 0,
    } else 0;
    if (conversation_id.len == 0 or seq == 0) return;

    const result = db_postgres.getClient().queryParams(
        "SELECT sender_id, receiver_id, group_id, client_msg_id, server_msg_id, content, seq, send_time, content_type, session_type FROM messages WHERE conversation_id = $1 AND seq = $2 LIMIT 1",
        &.{ .{ .string = conversation_id }, .{ .int = seq } },
    ) catch return;
    defer {
        for (result.rows) |row| {
            for (row) |cell| allocator.free(cell);
            allocator.free(row);
        }
        allocator.free(result.rows);
    }
    if (result.rows.len == 0 or result.rows[0].len < 10) return;
    const row = result.rows[0];
    const msg_data = sdkws.MsgData{
        .send_id = row[0],
        .recv_id = row[1],
        .group_id = row[2],
        .client_msg_id = row[3],
        .server_msg_id = row[4],
        .content = row[5],
        .seq = std.fmt.parseInt(i64, row[6], 10) catch 0,
        .send_time = std.fmt.parseInt(i64, row[7], 10) catch 0,
        .content_type = std.fmt.parseInt(i32, row[8], 10) catch 0,
        .session_type = std.fmt.parseInt(i32, row[9], 10) catch 0,
    };
    const sender_id = row[0];
    const receiver_id = row[1];

    switch (msg_data.session_type) {
        1 => { // Single: receiver + sender sync.
            const targets = [_][]const u8{ receiver_id, sender_id };
            for (targets) |target| {
                if (target.len == 0) continue;
                if (ws_module.hasLocalClient(target)) {
                    ws_module.pushMsgProtobuf(target, conversation_id, msg_data);
                } else if (ws_fanout.isEnabled()) {
                    ws_fanout.publishMessage(conversation_id, msg_data.server_msg_id, &.{target}, msg_data);
                }
            }
        },
        2 => { // Group: every member (sender included via membership).
            const members = group.getGroupMembers(msg_data.group_id) catch return;
            defer {
                for (members) |m| allocator.free(m.user_id);
                allocator.free(members);
            }
            var remote = std.ArrayList([]const u8).empty;
            defer remote.deinit(allocator);
            for (members) |member| {
                if (ws_module.hasLocalClient(member.user_id)) {
                    ws_module.pushMsgProtobuf(member.user_id, conversation_id, msg_data);
                } else if (ws_fanout.isEnabled()) {
                    remote.append(allocator, member.user_id) catch {};
                }
            }
            if (ws_fanout.isEnabled() and remote.items.len > 0) {
                ws_fanout.publishMessage(conversation_id, msg_data.server_msg_id, remote.items, msg_data);
            }
        },
        else => {}, // Notification-session rows are tips, not editable chat messages.
    }
}

fn onFriendRemarkSet(ev: core.Event) void {
    core.logInfo("[EventBus] Friend remark set: {s}", .{ev.payload});
    const allocator = core.getAllocator();
    var parsed = std.json.parseFromSlice(std.json.Value, allocator, ev.payload, .{}) catch return;
    defer parsed.deinit();
    const obj = parsed.value.object;
    const owner = payloadField(obj, "owner");
    const friend_id = payloadField(obj, "friend");
    if (owner.len == 0 or friend_id.len == 0) return;
    const content = std.json.Stringify.valueAlloc(allocator, .{
        .ownerUserID = owner,
        .friendUserID = friend_id,
    }, .{}) catch return;
    defer allocator.free(content);
    sendTip(owner, owner, "", .friend_remark_set, content);
}

fn onGroupDeleted(ev: core.Event) void {
    core.logInfo("[EventBus] Group deleted: {s}", .{ev.payload});
    const allocator = core.getAllocator();
    var parsed = std.json.parseFromSlice(std.json.Value, allocator, ev.payload, .{}) catch return;
    defer parsed.deinit();
    const obj = parsed.value.object;
    const gid = payloadField(obj, "group_id");
    if (gid.len == 0) return;
    const content = std.json.Stringify.valueAlloc(allocator, .{ .groupID = gid }, .{}) catch return;
    defer allocator.free(content);
    // The dismiss transaction already deleted every membership row, so
    // the member list rides in the event payload (snapshotted pre-delete
    // by the group service). One direct tip per ex-member: each lands in
    // that member's n_<group> conversation, mirroring the kicked path.
    if (obj.get("members")) |mv| {
        if (mv == .array) {
            for (mv.array.items) |item| {
                if (item != .string or item.string.len == 0) continue;
                sendTip("", item.string, gid, .group_dismissed, content);
            }
            return;
        }
    }
    sendTip("", "", gid, .group_dismissed, content);
}

fn onGroupMuted(ev: core.Event) void {
    core.logInfo("[EventBus] Group muted changed: {s}", .{ev.payload});
    const allocator = core.getAllocator();
    var parsed = std.json.parseFromSlice(std.json.Value, allocator, ev.payload, .{}) catch return;
    defer parsed.deinit();
    const obj = parsed.value.object;
    const gid = payloadField(obj, "group_id");
    if (gid.len == 0) return;
    const muted = if (obj.get("muted")) |v| switch (v) {
        .bool => |b| b,
        else => false,
    } else false;
    const content = std.json.Stringify.valueAlloc(allocator, .{ .groupID = gid }, .{}) catch return;
    defer allocator.free(content);
    sendTip("", "", gid, if (muted) .group_muted else .group_cancel_muted, content);
}

fn onGroupMemberInfoChanged(ev: core.Event) void {
    core.logInfo("[EventBus] Group member info changed: {s}", .{ev.payload});
    const allocator = core.getAllocator();
    var parsed = std.json.parseFromSlice(std.json.Value, allocator, ev.payload, .{}) catch return;
    defer parsed.deinit();
    const obj = parsed.value.object;
    const gid = payloadField(obj, "group_id");
    const uid = payloadField(obj, "user_id");
    if (gid.len == 0 or uid.len == 0) return;
    const content = std.json.Stringify.valueAlloc(allocator, .{
        .groupID = gid,
        .userID = uid,
    }, .{}) catch return;
    defer allocator.free(content);
    sendTip(uid, "", gid, .group_member_info_set, content);
}

/// 1300 ConversationChange self-tips for user-initiated conversation
/// create/update/delete (set_conversations path; the per-message sync
/// upserts go through persistence directly and never emit these).
fn onConversationChanged(ev: core.Event) void {
    core.logInfo("[EventBus] Conversation changed: {s}", .{ev.payload});
    const allocator = core.getAllocator();
    var parsed = std.json.parseFromSlice(std.json.Value, allocator, ev.payload, .{}) catch return;
    defer parsed.deinit();
    const obj = parsed.value.object;
    const owner = payloadField(obj, "owner");
    const cid = payloadField(obj, "conversation_id");
    if (owner.len == 0 or cid.len == 0) return;
    const content = std.json.Stringify.valueAlloc(allocator, .{
        .userID = owner,
        .conversationID = cid,
    }, .{}) catch return;
    defer allocator.free(content);
    sendTip(owner, owner, "", .conversation_change, content);
}

fn subscribeEvents() !void {
    const eb = core.getEventBus();

    try eb.subscribe(.user_created, onUserCreated, "gateway");
    // High-volume handlers dispatch on the zmodu WorkerPool (async bus)
    try eb.subscribeAsync(.user_online, onUserOnline, "gateway");
    try eb.subscribeAsync(.user_offline, onUserOffline, "gateway");
    try eb.subscribeAsync(.message_sent, onMessageSent, "push");
    try eb.subscribeAsync(.message_sent, bot.onMessageSent, "bot");
    try eb.subscribeAsync(.message_modified, onMessageModified, "push");
    try eb.subscribeAsync(.message_recalled, onMessageRecalled, "push");
    try eb.subscribe(.message_deleted, onMessageDeleted, "push");
    try eb.subscribeAsync(.conversation_created, onConversationChanged, "gateway");
    try eb.subscribeAsync(.conversation_updated, onConversationChanged, "gateway");
    try eb.subscribeAsync(.conversation_deleted, onConversationChanged, "gateway");
    try eb.subscribeAsync(.user_updated, onUserUpdated, "gateway");
    try eb.subscribeAsync(.group_created, onGroupCreated, "gateway");
    try eb.subscribeAsync(.group_member_joined, onGroupMemberJoined, "gateway");
    try eb.subscribeAsync(.group_member_left, onGroupMemberLeft, "gateway");
    try eb.subscribeAsync(.group_member_role_changed, onGroupMemberRoleChanged, "gateway");
    try eb.subscribeAsync(.group_updated, onGroupUpdated, "gateway");
    try eb.subscribeAsync(.group_deleted, onGroupDeleted, "gateway");
    try eb.subscribeAsync(.group_muted, onGroupMuted, "gateway");
    try eb.subscribeAsync(.group_member_info_changed, onGroupMemberInfoChanged, "gateway");
    try eb.subscribeAsync(.group_member_muted, onGroupMemberMuted, "gateway");
    try eb.subscribeAsync(.friend_requested, onFriendRequested, "gateway");
    try eb.subscribeAsync(.friend_accepted, onFriendAccepted, "gateway");
    try eb.subscribeAsync(.friend_declined, onFriendDeclined, "gateway");
    try eb.subscribeAsync(.friend_deleted, onFriendDeleted, "gateway");
    try eb.subscribeAsync(.friend_remark_set, onFriendRemarkSet, "gateway");
    try eb.subscribeAsync(.friend_info_updated, onFriendInfoUpdated, "gateway");
    try eb.subscribeAsync(.black_added, onBlackAdded, "gateway");
    try eb.subscribeAsync(.black_removed, onBlackRemoved, "gateway");

    // Complete After-callback matrix: every emitted event is eligible for
    // external webhook delivery (actual delivery still gated by config).
    inline for (@typeInfo(core.EventType).@"enum".field_values) |value| {
        const et: core.EventType = @fromBackingInt(@intCast(value));
        try eb.subscribeAsync(et, onWebhookAfter, "webhook");
    }

    // Group application tips (contentType 1503/1505/1506) are emitted by the
    // group service through this injected sink: persisted in the `n_*`
    // notification conversations and pushed via `notificationMsgs`, without a
    // group → message module import (message already depends on group).
    group.setNotificationSink(sendTip);
}

pub fn main(init: std.process.Init) !void {
    const allocator = init.gpa;

    // Initialize core infrastructure first (before zmodu Application)
    try core.init(allocator, init.io);
    // crontask worker thread spawns in its module start() — its io must be
    // set before that or the 1s-slice loop spins unslept (and the non-atomic
    // read may stay hoisted at null for the thread's lifetime).
    crontask.setIo(init.io);
    core.initMetrics();

    core.logInfo("========================================", .{});
    core.logInfo("  ZIM Server v0.4.0 (Modulith)", .{});
    core.logInfo("  OpenIM Server Rewrite in Zig", .{});
    core.logInfo("  Framework: zmodu v0.43.21", .{});
    core.logInfo("  Mode: Deep Integration (ThreadSafeEventBus + WorkerPool + RuntimeOptions)", .{});
    core.logInfo("========================================", .{});

    // Structured startup event (readable JSON) — same sink as access logs.
    core.logJson(.{ .event = "zim_startup", .version = "0.4.0", .framework = "zmodu-0.43.21", .mode = "modulith" });

    // Initialize Application using the zmodu ApplicationBuilder (fluent API)
    // zmodu v0.43.21's comptime ModuleGraph.analyze (new allowed_dependencies /
    // internal checks) calls helpers without an inner quota; raise the frame
    // budget so zim's 20-module graph builds (same class as EvalQuota.forUnits).
    @setEvalBranchQuota(1_000_000);
    var app_builder = zmodu.builder(allocator, init.io);
    var app = try app_builder
        .withName("zim")
        .withValidation(true)
        .withAutoDocs(true)
        .withDocsPath("modules.puml")
        .build(.{
        config_mod,
        event_bus_mod,
        db_postgres_mod,
        admin_mod,
        bot_mod,
        user_mod,
        auth_mod,
        conversation_mod,
        message_mod,
        group_mod,
        friend_mod,
        office_mod,
        organization_mod,
        queue_mod,
        push_mod,
        third_mod,
        crontask_mod,
        ws_module_mod,
        ws_fanout_mod,
        gateway_mod,
    });
    core.setApp(&app);
    defer {
        app.deinit();
        core.deinit();
    }

    // Start all modules (calls init() in dependency order)
    // ZIM_CONFIG / ${ENV} expansion must be available before the config module
    // initializes (module init reads config.yaml).
    config.setEnviron(init.environ_map);
    try app.start();
    core.logInfo("All modules started", .{});

    // zent ORM layer (Phase-0 pilot): pooled typed client on the same DB.
    // Non-fatal by design — the legacy db_postgres client stays authoritative
    // while persistence migrates table by table (see docs/zent-migration.md).
    {
        const zent_db = @import("zent_db.zig");
        const zcfg = config.getConfig().database;
        if (zent_db.init(allocator, zcfg.host, zcfg.port, zcfg.name, zcfg.user, zcfg.password)) {
            core.logInfo("zent ORM layer ready (pilot: users)", .{});
        } else |err| {
            core.logJson(.{ .event = "zent_init_failed", .err = @errorName(err) });
        }
    }
    // Declared after the app/core defer so the zent pool closes first (LIFO).
    defer @import("zent_db.zig").deinit();

    // Phase 2 bus dispatch (docs/architecture-split.md): needs the cluster
    // bus that ws_fanout started during app.start(). Its deinit defer is
    // declared after the zent one so LIFO stops the logic workers before
    // the zent pool closes. Non-fatal — ws_bus falls back to inline.
    ws_module.initBusDispatch() catch |err| {
        core.logJson(.{ .event = "ws_bus_init_failed", .err = @errorName(err) });
    };
    defer ws_module.deinitBusDispatch();

    // Admin seed uses the zent-backed persistence layer, so it must run after
    // zent_db.init() above. Weak/default secrets intentionally skip seeding.
    admin.ensureAdminSeed() catch |err| {
        core.logJson(.{ .event = "admin_seed_failed", .err = @errorName(err) });
    };

    // Report per-module runtime resource usage (zmodu ModuleRuntime)
    for ([_][]const u8{ "gateway", "websocket", "push", "db_postgres", "auth", "message", "crontask" }) |name| {
        if (core.getModuleRuntime(name)) |rt| {
            if (rt.getWorkerPoolStats()) |stats| {
                core.logInfo("[Runtime] module '{s}': worker pool {d} workers, {d} pending, {d} completed, {d} rejected", .{
                    name, stats.total_workers, stats.pending_count, stats.completed_tasks, stats.rejected_tasks,
                });
            }
        }
    }

    // JSON log file output (with rotation) when configured
    const cfg = config.getConfig();
    // Region label for multi-region deployments (empty in single-region).
    core.logJson(.{ .event = "zim_region", .region = cfg.gateway.region, .instance_id = cfg.gateway.instance_id });
    if (cfg.log.file.len > 0) {
        core.initLogFile(cfg.log.file, cfg.log.max_size) catch {
            core.logWarn("Failed to open JSON log file {s} — stderr only", .{cfg.log.file});
        };
    }

    // Initialize third-party services (RustFS object storage)
    // The JWT secret must not be a shipped default in production.
    const weak_secret = config.isWeakJwtSecret(cfg.jwt.secret);
    if (weak_secret and cfg.jwt.require_strong_secret) {
        core.logErr("Refusing to start: [jwt] secret is a shipped/default value and require_strong_secret=true. Generate one with `openssl rand -hex 32` and set it via [jwt] secret / ZIM_JWT_SECRET.", .{});
        return error.WeakJwtSecret;
    }
    if (weak_secret) {
        core.logWarn("JWT secret is the default value — set [jwt] secret in config.yaml before production!", .{});
    }
    // Admin surface credential: separate from the JWT signer by default is an
    // operational hardening win (leaking one no longer grants the other).
    if (config.adminSecretIsFallback(cfg)) {
        core.logJson(.{
            .event = "admin_secret_fallback",
            .level = "warn",
            .message = "[admin] secret is empty; X-Admin-Secret (and /auth/get_admin_token) fall back to [jwt] secret. Set a separate [admin] secret (ZIM_ADMIN_SECRET) in production.",
        });
    }
    // Object-storage defaults (`zim` / `zim-secret`) are in every template.
    // Warn instead of refusing boot: media uploads are optional for many
    // deployments, and a hard failure here would also block DB-only setups.
    if (cfg.jwt.require_strong_secret and config.isWeakObjectStorageSecret(cfg.object_storage.access_key, cfg.object_storage.secret_key)) {
        core.logJson(.{
            .event = "config_weak_object_storage_secret",
            .level = "warn",
            .access_key = cfg.object_storage.access_key,
            .message = "object_storage credentials are repository defaults; set [object_storage] access_key/secret_key (ZIM_S3_*) before production",
        });
    }
    try third.initStorage(.{
        .endpoint = cfg.object_storage.endpoint,
        .access_key = cfg.object_storage.access_key,
        .secret_key = cfg.object_storage.secret_key,
        .bucket = cfg.object_storage.bucket,
        .region = cfg.object_storage.region,
        .use_ssl = cfg.object_storage.use_ssl,
        .force_path_style = cfg.object_storage.force_path_style,
        .public_endpoint = cfg.object_storage.public_endpoint,
    }, db_postgres.getClient(), allocator);

    // Subscribe to cross-module events
    try subscribeEvents();
    const eb = core.getEventBus();
    core.logInfo("EventBus: {d} subscriptions active, {d} events published", .{ eb.getEventCount(), eb.getPublishedCount() });

    // Log module status
    core.logInfo("Users: {d} registered", .{user.userCount()});
    core.logInfo("Conversations: {d} active", .{conversation.conversationCount()});
    core.logInfo("Messages: {d} stored", .{message.messageCount()});
    core.logInfo("Groups: {d} created", .{group.groupCount()});

    // Wire RTC participant scoping into the websocket signal handler (callback
    // keeps websocket free of a gateway module dependency).
    ws_module.setSignalParticipantsProvider(&gateway.getRtcParticipantIds);

    // Start HTTP + WebSocket servers (non-blocking)
    try gateway.startHttpServer(init.io, allocator, config.getConfig().gateway.http_port);
    try ws_module.startServer(init.io, allocator, config.getConfig().gateway.ws_port);

    core.logInfo("========================================", .{});
    core.logInfo("  Server ready!", .{});
    core.logInfo("  HTTP: http://0.0.0.0:{d}", .{config.getConfig().gateway.http_port});
    core.logInfo("  WS:   ws://0.0.0.0:{d}", .{config.getConfig().gateway.ws_port});
    core.logInfo("========================================", .{});

    // Run with graceful shutdown (SIGINT/SIGTERM handling)
    try app.run();
}
