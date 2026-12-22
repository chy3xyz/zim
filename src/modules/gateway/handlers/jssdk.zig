// Domain handlers split from gateway/handlers.zig.
// Handler bodies are verbatim copies; routes live in ../handlers.zig.
// File: jssdk.zig

const std = @import("std");
const core = @import("core");
const zmodu = @import("zmodu");
const http = zmodu.http;
const user_mod = @import("../../user/api.zig");
const conversation_mod = @import("../../conversation/api.zig");
const message_mod = @import("../../message/api.zig");
const group_mod = @import("../../group/api.zig");
const dto = @import("../dto.zig");
const GatewayRoutes = @import("../handlers.zig").GatewayRoutes;
const helpers = @import("helpers.zig");
const sendOk = helpers.sendOk;
const sendFail = helpers.sendFail;

const JsConvJson = @TypeOf(dto.conversationToJson(@as(conversation_mod.Conversation, undefined)));

const JsMsgJson = @TypeOf(dto.messageToJson(@as(message_mod.Message, undefined)));

const JsUserJson = @TypeOf(dto.userToJson(@as(user_mod.User, undefined)));

const JsGroupJson = @TypeOf(dto.groupToJson(@as(group_mod.Group, undefined)));

const JsConvMsg = struct {
    conversation: JsConvJson,
    lastMsg: JsMsgJson,
    user: ?JsUserJson = null,
    group: ?JsGroupJson = null,
    maxSeq: i64,
    readSeq: i64,
};

pub fn buildJsConversation(c: conversation_mod.Conversation) JsConvMsg {
    return buildJsConversationPrefetched(c, null, false, null, false, null, false);
}

fn buildJsConversationPrefetched(
    c: conversation_mod.Conversation,
    prefetched_user: ?user_mod.User,
    user_prefetch_applied: bool,
    prefetched_msg: ?message_mod.Message,
    msg_prefetch_applied: bool,
    prefetched_group: ?group_mod.Group,
    group_prefetch_applied: bool,
) JsConvMsg {
    var msg = JsConvMsg{
        .conversation = dto.conversationToJson(c),
        .lastMsg = undefined,
        .maxSeq = c.max_seq,
        .readSeq = c.has_read_seq,
    };
    if (msg_prefetch_applied) {
        if (prefetched_msg) |m| msg.lastMsg = dto.messageToJson(m);
    } else if (message_mod.getMessages(c.conversation_id, 0, 1)) |msgs| {
        if (msgs.len > 0) msg.lastMsg = dto.messageToJson(msgs[0]);
    } else |_| {}
    if (c.conversation_type == .single) {
        if (user_prefetch_applied) {
            if (prefetched_user) |user| msg.user = dto.userToJson(user);
        } else if (user_mod.getUser(c.user_id)) |u| {
            if (u) |user| msg.user = dto.userToJson(user);
        } else |_| {}
    } else if (c.conversation_type == .group) {
        if (group_prefetch_applied) {
            if (prefetched_group) |g| msg.group = dto.groupToJson(g);
        } else if (group_mod.getGroup(c.group_id)) |g| msg.group = dto.groupToJson(g);
    }
    return msg;
}

pub fn sendJssdkConversations(ctx: *http.Context, convs: []conversation_mod.Conversation) anyerror!void {
    const allocator = core.getAllocator();
    var unique_user_ids = std.ArrayList([]const u8).empty;
    defer unique_user_ids.deinit(allocator);
    var seen_user_ids = std.StringHashMap(void).init(allocator);
    defer seen_user_ids.deinit();
    for (convs) |c| {
        if (c.conversation_type != .single) continue;
        if (seen_user_ids.contains(c.user_id)) continue;
        try seen_user_ids.put(c.user_id, {});
        try unique_user_ids.append(allocator, c.user_id);
    }

    var prefetched_users: []user_mod.User = &.{};
    var user_prefetch_applied = unique_user_ids.items.len == 0;
    var user_index = std.StringHashMap(usize).init(allocator);
    defer user_index.deinit();
    if (unique_user_ids.items.len > 0) {
        if (user_mod.getUsersByIds(unique_user_ids.items)) |loaded| {
            prefetched_users = loaded;
            for (loaded, 0..) |u, i| {
                try user_index.put(u.user_id, i);
            }
            user_prefetch_applied = true;
        } else |_| {}
    }

    // Prefetch latest message per conversation in ONE query.
    var unique_conv_ids = std.ArrayList([]const u8).empty;
    defer unique_conv_ids.deinit(allocator);
    var seen_conv_ids = std.StringHashMap(void).init(allocator);
    defer seen_conv_ids.deinit();
    for (convs) |c| {
        if (seen_conv_ids.contains(c.conversation_id)) continue;
        try seen_conv_ids.put(c.conversation_id, {});
        try unique_conv_ids.append(allocator, c.conversation_id);
    }

    var prefetched_msgs: []message_mod.Message = &.{};
    var msg_prefetch_applied = unique_conv_ids.items.len == 0;
    var msg_index = std.StringHashMap(usize).init(allocator);
    defer msg_index.deinit();
    if (unique_conv_ids.items.len > 0) {
        if (message_mod.getLatestMessagesByConversationIds(allocator, unique_conv_ids.items)) |loaded| {
            prefetched_msgs = loaded;
            for (loaded, 0..) |m, i| {
                try msg_index.put(m.conversation_id, i);
            }
            msg_prefetch_applied = true;
        } else |_| {}
    }

    // Prefetch all referenced groups in ONE query.
    var unique_group_ids = std.ArrayList([]const u8).empty;
    defer unique_group_ids.deinit(allocator);
    var seen_group_ids = std.StringHashMap(void).init(allocator);
    defer seen_group_ids.deinit();
    for (convs) |c| {
        if (c.conversation_type != .group) continue;
        if (seen_group_ids.contains(c.group_id)) continue;
        try seen_group_ids.put(c.group_id, {});
        try unique_group_ids.append(allocator, c.group_id);
    }

    var prefetched_groups: []group_mod.Group = &.{};
    var group_prefetch_applied = unique_group_ids.items.len == 0;
    var group_index = std.StringHashMap(usize).init(allocator);
    defer group_index.deinit();
    if (unique_group_ids.items.len > 0) {
        if (group_mod.getGroupsByIds(unique_group_ids.items)) |loaded| {
            prefetched_groups = loaded;
            for (loaded, 0..) |g, i| {
                try group_index.put(g.group_id, i);
            }
            group_prefetch_applied = true;
        } else |_| {}
    }

    var list = std.ArrayList(JsConvMsg).empty;
    defer list.deinit(allocator);
    var unread_total: i64 = 0;
    for (convs) |c| {
        unread_total += c.max_seq - c.has_read_seq;
        var prefetched_user: ?user_mod.User = null;
        if (c.conversation_type == .single and user_prefetch_applied) {
            if (user_index.get(c.user_id)) |i| {
                prefetched_user = prefetched_users[i];
            }
        }
        var prefetched_msg: ?message_mod.Message = null;
        if (msg_prefetch_applied) {
            if (msg_index.get(c.conversation_id)) |i| {
                prefetched_msg = prefetched_msgs[i];
            }
        }
        var prefetched_group: ?group_mod.Group = null;
        if (c.conversation_type == .group and group_prefetch_applied) {
            if (group_index.get(c.group_id)) |i| {
                prefetched_group = prefetched_groups[i];
            }
        }
        try list.append(allocator, buildJsConversationPrefetched(
            c,
            prefetched_user,
            user_prefetch_applied,
            prefetched_msg,
            msg_prefetch_applied,
            prefetched_group,
            group_prefetch_applied,
        ));
    }
    return sendOk(ctx, .{ .unreadCount = unread_total, .conversations = list.items });
}

pub fn handleJssdkGetConversations(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const Req = struct {
        ownerUserID: []const u8,
        conversationIDs: ?[][]const u8 = null,
    };
    const req = ctx.bindJson(Req) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    try helpers.ensureRequestUser(ctx, req.ownerUserID);
    var convs = std.ArrayList(conversation_mod.Conversation).empty;
    defer convs.deinit(core.getAllocator());
    if (req.conversationIDs) |ids| {
        for (ids) |id| {
            if (conversation_mod.getConversation(req.ownerUserID, id)) |c| {
                if (c) |conv| try convs.append(core.getAllocator(), conv);
            } else |_| {}
        }
    } else {
        const all = conversation_mod.getConversationsByOwner(req.ownerUserID) catch |err| {
            return sendFail(ctx, core.ErrorCode.get_all_conversations, @errorName(err));
        };
        for (all) |c| try convs.append(core.getAllocator(), c);
    }
    return sendJssdkConversations(ctx, convs.items);
}

pub fn handleJssdkGetActiveConversations(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const Req = struct {
        ownerUserID: []const u8,
        count: i64 = 20,
    };
    const req = ctx.bindJson(Req) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    try helpers.ensureRequestUser(ctx, req.ownerUserID);
    const all = conversation_mod.getConversationsByOwner(req.ownerUserID) catch |err| {
        return sendFail(ctx, core.ErrorCode.get_all_conversations, @errorName(err));
    };
    // Most recently active conversations first
    var list = std.ArrayList(conversation_mod.Conversation).empty;
    defer list.deinit(core.getAllocator());
    for (all) |c| try list.append(core.getAllocator(), c);
    std.mem.sort(conversation_mod.Conversation, list.items, {}, struct {
        fn lt(_: void, a: conversation_mod.Conversation, b: conversation_mod.Conversation) bool {
            return a.latest_msg_send_time > b.latest_msg_send_time;
        }
    }.lt);
    const take: usize = if (req.count > 0) @intCast(req.count) else list.items.len;
    return sendJssdkConversations(ctx, if (take < list.items.len) list.items[0..take] else list.items);
}
