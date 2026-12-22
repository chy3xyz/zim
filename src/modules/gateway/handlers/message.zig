// Domain handlers split from gateway/handlers.zig.
// Handler bodies are verbatim copies; routes live in ../handlers.zig.
// File: message.zig

const std = @import("std");
const core = @import("core");
const zmodu = @import("zmodu");
const http = zmodu.http;
const auth_mod = @import("../../auth/api.zig");
const conversation_mod = @import("../../conversation/api.zig");
const group_mod = @import("../../group/api.zig");
const message_mod = @import("../../message/api.zig");
const dto = @import("../dto.zig");
const GatewayRoutes = @import("../handlers.zig").GatewayRoutes;
const helpers = @import("helpers.zig");
const sendOk = helpers.sendOk;
const sendOkDataJson = helpers.sendOkDataJson;
const sendFail = helpers.sendFail;
const getBearerToken = helpers.getBearerToken;

pub fn handleBatchSendMsg(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const BatchReq = struct {
        sendID: []const u8,
        recvIDs: [][]const u8,
        content: []const u8,
        contentType: i16 = 101,
        sessionType: i16 = 1,
    };
    const req = ctx.bindJson(BatchReq) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    try helpers.ensureRequestUser(ctx, req.sendID);
    const session_type = switch (req.sessionType) {
        1 => message_mod.SessionType.single,
        2 => message_mod.SessionType.group,
        else => message_mod.SessionType.single,
    };
    const content_type = switch (req.contentType) {
        101 => message_mod.ContentType.text,
        102 => message_mod.ContentType.image,
        else => message_mod.ContentType.text,
    };
    for (req.recvIDs) |recv_id| {
        _ = message_mod.sendMessage(.{
            .send_id = req.sendID,
            .recv_id = recv_id,
            .session_type = session_type,
            .content_type = content_type,
            .content = req.content,
        }) catch continue;
    }
    return sendOk(ctx, null);
}

pub fn handleCheckMsgIsSendSuccess(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const CheckReq = struct {
        clientMsgID: []const u8,
    };
    const req = ctx.bindJson(CheckReq) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    const success = message_mod.checkMsgSendSuccess(req.clientMsgID);
    return sendOk(ctx, .{ .success = success });
}

pub fn handleClearConversationMsg(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const ClearReq = struct {
        conversationID: []const u8,
    };
    const req = ctx.bindJson(ClearReq) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    const caller = helpers.getAuthenticatedUserID(ctx) orelse return sendFail(ctx, 401, "Unauthorized");
    if (conversation_mod.getConversation(caller, req.conversationID) catch null == null) {
        return sendFail(ctx, core.ErrorCode.forbidden, "not a conversation participant");
    }
    message_mod.clearConversationMessages(req.conversationID) catch |err| {
        return sendFail(ctx, core.ErrorCode.clear_conversation_msg, @errorName(err));
    };
    return sendOk(ctx, null);
}

pub fn handleDeleteMsgPhysical(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const DeleteReq = struct {
        conversationID: []const u8,
        msgIDs: [][]const u8,
    };
    const req = ctx.bindJson(DeleteReq) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    const caller = helpers.getAuthenticatedUserID(ctx) orelse return sendFail(ctx, 401, "Unauthorized");
    if (conversation_mod.getConversation(caller, req.conversationID) catch null == null) {
        return sendFail(ctx, core.ErrorCode.forbidden, "not a conversation participant");
    }
    const count = message_mod.deleteMsgPhysical(req.conversationID, req.msgIDs, caller) catch |err| {
        return sendFail(ctx, core.ErrorCode.delete_msg_physical, @errorName(err));
    };
    return sendOk(ctx, .{ .deletedCount = count });
}

pub fn handleDeleteMsgPhysicalBySeq(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const DelReq = struct {
        conversationID: []const u8,
        seqs: []i64,
    };
    const req = ctx.bindJson(DelReq) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    const caller = helpers.getAuthenticatedUserID(ctx) orelse return sendFail(ctx, 401, "Unauthorized");
    if (conversation_mod.getConversation(caller, req.conversationID) catch null == null) {
        return sendFail(ctx, core.ErrorCode.forbidden, "not a conversation participant");
    }
    var msg_ids = std.ArrayList([]const u8).empty;
    defer msg_ids.deinit(core.getAllocator());
    for (req.seqs) |seq| {
        if (message_mod.getClientMsgIdBySeq(req.conversationID, seq)) |msg_id| {
            try msg_ids.append(core.getAllocator(), msg_id);
        }
    }
    const count = message_mod.deleteMsgPhysical(req.conversationID, msg_ids.items, caller) catch |err| {
        return sendFail(ctx, core.ErrorCode.delete_msg_physical_by_seq, @errorName(err));
    };
    return sendOk(ctx, .{ .deletedCount = count });
}

pub fn handleDeleteMsgs(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const DeleteMsgsReq = struct {
        conversationID: []const u8,
        seqs: []i64,
        userID: []const u8,
    };
    const req = ctx.bindJson(DeleteMsgsReq) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    try helpers.ensureRequestUser(ctx, req.userID);
    const count = message_mod.deleteMessages(req.conversationID, req.seqs, req.userID) catch |err| {
        return sendFail(ctx, core.ErrorCode.delete_msgs, @errorName(err));
    };
    return sendOk(ctx, .{ .deletedCount = count });
}

pub fn handleGetConversationsHasReadAndMaxSeq(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const GetReq = struct {
        ownerUserID: []const u8,
        conversationIDs: [][]const u8,
    };
    const req = ctx.bindJson(GetReq) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    try helpers.ensureRequestUser(ctx, req.ownerUserID);
    var results = std.ArrayList(struct { conversationID: []const u8, hasReadSeq: i64, maxSeq: i64 }).empty;
    defer results.deinit(core.getAllocator());
    for (req.conversationIDs) |cid| {
        if (conversation_mod.getConversation(req.ownerUserID, cid) catch null) |c| {
            try results.append(core.getAllocator(), .{ .conversationID = cid, .hasReadSeq = c.has_read_seq, .maxSeq = c.max_seq });
        }
    }
    return sendOk(ctx, .{ .conversations = results.items });
}

pub fn handleGetGroupMessageHasRead(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const ReadReq = struct {
        conversationID: []const u8,
        clientMsgID: []const u8,
        userID: []const u8,
    };
    const req = ctx.bindJson(ReadReq) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    try helpers.ensureRequestUser(ctx, req.userID);
    const has_read = message_mod.getGroupMessageHasRead(req.conversationID, req.clientMsgID, req.userID);
    return sendOk(ctx, .{ .hasRead = has_read });
}

pub fn handleGetGroupMessageReadNum(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const ReadReq = struct {
        conversationID: []const u8,
        clientMsgID: []const u8,
    };
    const req = ctx.bindJson(ReadReq) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    const result = message_mod.getGroupMessageReadNum(req.conversationID, req.clientMsgID);
    return sendOk(ctx, .{ .readNum = result.read_num, .unreadNum = result.unread_num });
}

/// Group message receipt detail page (read-status UI data path).
///
/// Request: `{groupID, clientMsgID, page?, size?, offset?, count?}` —
/// `conversationID` is accepted as an alternative to `groupID`.
/// Response: `{total, hasReadCount, unreadCount, readMembers:[{userID,
/// nickname, faceURL, readTime}]}` where `readTime` is epoch milliseconds.
/// Caller must be a member of the group.
pub fn handleGetGroupMessageReadMembers(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const ReadReq = struct {
        groupID: []const u8 = "",
        conversationID: []const u8 = "",
        clientMsgID: []const u8 = "",
        page: i64 = 1,
        size: i64 = 50,
        offset: ?i64 = null,
        count: ?i64 = null,
    };
    const req = ctx.bindJson(ReadReq) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    if (req.clientMsgID.len == 0) return sendFail(ctx, 400, "clientMsgID required");

    const allocator = core.getAllocator();
    const has_group_conv = std.mem.startsWith(u8, req.conversationID, "sg_") and req.conversationID.len > 3;
    // The conversation ID (when present) is authoritative: membership must be
    // checked against the same group the receipt rows belong to.
    const group_id = if (has_group_conv)
        req.conversationID[3..]
    else if (req.groupID.len > 0)
        req.groupID
    else
        return sendFail(ctx, 400, "groupID required");
    const conversation_id = if (has_group_conv)
        req.conversationID
    else
        try std.fmt.allocPrint(allocator, "sg_{s}", .{group_id});

    // Membership is enforced against the token identity, never the body.
    const viewer = helpers.getAuthenticatedUserID(ctx) orelse return sendFail(ctx, 401, "Unauthorized");
    if (group_mod.getMember(group_id, viewer) == null) {
        return sendFail(ctx, core.ErrorCode.forbidden, "group membership required");
    }

    const page_size = @min(@max(req.count orelse req.size, 1), 200);
    const page_no = if (req.page < 1) 1 else req.page;
    const offset = if (req.offset) |o| @max(o, 0) else (page_no - 1) * page_size;

    var page = message_mod.getGroupMessageReadMembers(allocator, conversation_id, req.clientMsgID, offset, page_size) catch |err| {
        return sendFail(ctx, 500, @errorName(err));
    };
    defer page.deinit(allocator);

    const ReadMemberJson = struct {
        userID: []const u8,
        nickname: []const u8,
        faceURL: []const u8,
        readTime: i64,
    };
    var members_json = std.ArrayList(ReadMemberJson).empty;
    defer members_json.deinit(allocator);
    for (page.read_members) |m| {
        try members_json.append(allocator, .{
            .userID = m.user_id,
            .nickname = m.nickname,
            .faceURL = m.face_url,
            .readTime = m.read_time,
        });
    }
    return sendOk(ctx, .{
        .total = page.total,
        .hasReadCount = page.has_read_count,
        .unreadCount = page.unread_count,
        .readMembers = members_json.items,
    });
}

pub fn handleGetSeq(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const SeqReq = struct {
        conversationID: []const u8,
    };
    const req = ctx.bindJson(SeqReq) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    const max_seq = message_mod.getMaxSeq(req.conversationID);
    return sendOk(ctx, .{ .maxSeq = max_seq });
}

pub fn handleGetServerTime(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const now = core.unixNowSeconds();
    return sendOk(ctx, .{ .serverTime = now });
}

pub fn handleMarkConversationAsRead(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const ReadReq = struct {
        ownerUserID: []const u8,
        conversationID: []const u8,
        hasReadSeq: i64,
    };
    const req = ctx.bindJson(ReadReq) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    try helpers.ensureRequestUser(ctx, req.ownerUserID);
    _ = conversation_mod.updateConversation(req.ownerUserID, req.conversationID, .{ .has_read_seq = req.hasReadSeq }) catch |err| {
        return sendFail(ctx, core.ErrorCode.mark_conversation_as_read, @errorName(err));
    };
    return sendOk(ctx, null);
}

pub fn handleMarkConversationRead(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const ReadReq = struct {
        ownerUserID: []const u8,
        conversationID: []const u8,
        hasReadSeq: i64,
    };
    const req = ctx.bindJson(ReadReq) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    try helpers.ensureRequestUser(ctx, req.ownerUserID);
    _ = conversation_mod.updateConversation(req.ownerUserID, req.conversationID, .{ .has_read_seq = req.hasReadSeq }) catch |err| {
        return sendFail(ctx, core.ErrorCode.mark_conversation_read, @errorName(err));
    };
    return sendOk(ctx, null);
}

pub fn handleMarkGroupMessageRead(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    // Two client shapes are accepted:
    //   legacy/Go: {conversationID, clientMsgID, userID}
    //   zim SDK:   {groupID, msgIDs | msgIDList}
    const ReadReq = struct {
        conversationID: []const u8 = "",
        groupID: []const u8 = "",
        clientMsgID: []const u8 = "",
        msgIDs: []const []const u8 = &.{},
        msgIDList: []const []const u8 = &.{},
        userID: []const u8 = "",
    };
    const req = ctx.bindJson(ReadReq) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    const caller = helpers.getAuthenticatedUserID(ctx) orelse return sendFail(ctx, 401, "Unauthorized");
    if (req.userID.len > 0 and !std.mem.eql(u8, req.userID, caller)) {
        return sendFail(ctx, core.ErrorCode.forbidden, "cannot mark messages read for another user");
    }

    const has_group_conv = std.mem.startsWith(u8, req.conversationID, "sg_") and req.conversationID.len > 3;
    // The conversation ID (when present) is authoritative for membership.
    const group_id = if (has_group_conv)
        req.conversationID[3..]
    else if (req.groupID.len > 0)
        req.groupID
    else
        return sendFail(ctx, 400, "groupID required");
    if (group_mod.getMember(group_id, caller) == null) {
        return sendFail(ctx, core.ErrorCode.forbidden, "group membership required");
    }
    const conversation_id = if (has_group_conv)
        req.conversationID
    else
        try std.fmt.allocPrint(core.getAllocator(), "sg_{s}", .{group_id});

    if (req.clientMsgID.len > 0) {
        _ = message_mod.trackGroupMessageRead(conversation_id, req.clientMsgID, caller);
    }
    for (req.msgIDs) |id| {
        if (id.len > 0) _ = message_mod.trackGroupMessageRead(conversation_id, id, caller);
    }
    for (req.msgIDList) |id| {
        if (id.len > 0) _ = message_mod.trackGroupMessageRead(conversation_id, id, caller);
    }
    return sendOk(ctx, null);
}

pub fn handleMarkMsgsAsRead(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const ReadReq = struct {
        conversationID: []const u8,
        seqs: []i64,
    };
    const req = ctx.bindJson(ReadReq) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    const reader = getReaderFromToken(ctx) orelse return sendFail(ctx, 401, "Unauthorized");
    for (req.seqs) |seq| {
        if (!message_mod.markMessageRead(reader, req.conversationID, seq)) {
            return sendFail(ctx, core.ErrorCode.db_error, "failed to mark messages read");
        }
        // Group conversations: seq-based marking must also feed the 2155
        // read-receipt path (the dedicated track endpoint is not the only
        // client entry point — SDKs mark read by seq here).
        if (std.mem.startsWith(u8, req.conversationID, "sg_")) {
            if (message_mod.getClientMsgIdBySeq(req.conversationID, seq)) |cid| {
                defer core.getAllocator().free(cid);
                _ = message_mod.trackGroupMessageRead(req.conversationID, cid, reader);
            }
        }
    }
    // Read receipt (Go: HasReadReceipt=2200 notification to the peer) — single
    // chats only; group read receipts use a separate mechanism.
    if (req.seqs.len > 0) {
        const last_seq = req.seqs[req.seqs.len - 1];
        if (conversation_mod.getConversation(reader, req.conversationID) catch null) |conv| {
            if (conv.conversation_type == .single and conv.user_id.len > 0) {
                const content = try std.fmt.allocPrint(core.getAllocator(), "{{\"conversationID\":\"{s}\",\"hasReadSeq\":{d}}}", .{ req.conversationID, last_seq });
                defer core.getAllocator().free(content);
                _ = message_mod.sendMessage(.{
                    .send_id = reader,
                    .recv_id = conv.user_id,
                    .session_type = .notification,
                    .content_type = .read_receipt,
                    .content = content,
                    .options = .{ .is_not_notification = true },
                }) catch {};
            }
        }
    }
    return sendOk(ctx, null);
}
/// Resolve the authenticated user id from the request token.
fn getReaderFromToken(ctx: *http.Context) ?[]const u8 {
    const token = getBearerToken(ctx) orelse return null;
    const info = auth_mod.parseToken(token) catch return null;
    return info.user_id;
}

pub fn handleMarkUserMessageRead(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const ReadReq = struct {
        conversationID: []const u8,
        seq: i64,
    };
    const req = ctx.bindJson(ReadReq) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    const reader = getReaderFromToken(ctx) orelse return sendFail(ctx, 401, "Unauthorized");
    _ = message_mod.markMessageRead(reader, req.conversationID, req.seq) or return sendFail(ctx, core.ErrorCode.db_error, "failed to mark message read");
    // Group conversations also feed the 2155 receipt path (see
    // handleMarkMsgsAsRead).
    if (std.mem.startsWith(u8, req.conversationID, "sg_")) {
        if (message_mod.getClientMsgIdBySeq(req.conversationID, req.seq)) |cid| {
            defer core.getAllocator().free(cid);
            _ = message_mod.trackGroupMessageRead(req.conversationID, cid, reader);
        }
    }
    return sendOk(ctx, null);
}

pub fn handleModifyMessage(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const ModifyReq = struct {
        conversationID: []const u8,
        seq: i64,
        userID: []const u8,
        newContent: []const u8,
    };
    const req = ctx.bindJson(ModifyReq) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    try helpers.ensureRequestUser(ctx, req.userID);
    _ = message_mod.modifyMessage(req.conversationID, req.seq, req.userID, req.newContent) catch |err| {
        return sendFail(ctx, core.ErrorCode.modify_message, @errorName(err));
    };
    return sendOk(ctx, null);
}

pub fn handlePullMsgBySeqs(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const PullReq = struct {
        conversationID: []const u8,
        seqList: []i64 = &.{},
        // OpenIM SDK pagination shape, used by the client recall fetch-on-miss
        // path: {userID, conversationID, begin, end, num, order}.
        userID: []const u8 = "",
        begin: i64 = 0,
        end: i64 = 0,
        num: i64 = 0,
        order: i64 = 0,
    };
    const req = ctx.bindJson(PullReq) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    if (req.conversationID.len == 0) return sendFail(ctx, 400, "conversationID required");

    var generated: ?[]i64 = null;
    defer if (generated) |s| core.getAllocator().free(s);
    const seqs: []const i64 = if (req.seqList.len > 0) req.seqList else blk: {
        if (req.begin <= 0) return sendFail(ctx, 400, "seqList or begin required");
        const end = if (req.end >= req.begin) req.end else req.begin;
        const span = end - req.begin + 1;
        const want = if (req.num > 0) @min(req.num, span) else span;
        const n: usize = @intCast(@min(want, 500));
        const list = try core.getAllocator().alloc(i64, n);
        for (0..n) |i| {
            const step: i64 = @intCast(i);
            // OpenIM: order 0 = newest first, otherwise ascending.
            list[i] = if (req.order == 0) end - step else req.begin + step;
        }
        generated = list;
        break :blk list;
    };

    const messages = message_mod.getMessagesBySeqList(req.conversationID, seqs) catch |err| {
        return sendFail(ctx, core.ErrorCode.pull_msg_by_seqs, @errorName(err));
    };
    // Build the array by hand: an empty result must not index messages[0].
    var json = std.ArrayList(u8).empty;
    defer json.deinit(core.getAllocator());
    try json.appendSlice(core.getAllocator(), "{\"messages\":[");
    for (messages, 0..) |m, i| {
        if (i > 0) try json.appendSlice(core.getAllocator(), ",");
        const item = std.json.Stringify.valueAlloc(core.getAllocator(), dto.messageToJson(m), .{}) catch |err| {
            return sendFail(ctx, core.ErrorCode.pull_msg_by_seqs, @errorName(err));
        };
        defer core.getAllocator().free(item);
        try json.appendSlice(core.getAllocator(), item);
    }
    try json.appendSlice(core.getAllocator(), "]}");
    return sendOkDataJson(ctx, json.items);
}

pub fn handleRevokeMsg(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const RevokeReq = struct {
        conversationID: []const u8,
        seq: i64,
        userID: []const u8,
    };
    const req = ctx.bindJson(RevokeReq) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    try helpers.ensureRequestUser(ctx, req.userID);
    _ = message_mod.recallMessage(req.conversationID, req.seq, req.userID) catch |err| {
        return sendFail(ctx, core.ErrorCode.revoke_msg, @errorName(err));
    };
    return sendOk(ctx, null);
}

pub fn handleSearchMsg(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const SearchReq = struct {
        conversationID: []const u8,
        keyword: []const u8,
        limit: i64 = 20,
    };
    const req = ctx.bindJson(SearchReq) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    const messages = message_mod.searchMessages(req.conversationID, req.keyword, req.limit) catch |err| {
        return sendFail(ctx, core.ErrorCode.search_msg, @errorName(err));
    };
    {
        var msgs_json = std.ArrayList(@TypeOf(dto.messageToJson(messages[0]))).empty;
        defer msgs_json.deinit(core.getAllocator());
        for (messages) |m| {
            try msgs_json.append(core.getAllocator(), dto.messageToJson(m));
        }
        return sendOk(ctx, .{ .messages = msgs_json.items });
    }
}

pub fn handleSendBusinessNotification(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const NotifyReq = struct {
        recvID: []const u8,
        content: []const u8,
    };
    const req = ctx.bindJson(NotifyReq) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    const msg = message_mod.sendBusinessNotification(req.recvID, req.content) catch |err| {
        return sendFail(ctx, core.ErrorCode.send_business_notification, @errorName(err));
    };
    return sendOk(ctx, .{
        .serverMsgID = msg.server_msg_id,
        .clientMsgID = msg.client_msg_id,
        .sendTime = msg.send_time,
    });
}

pub fn handleSendMessage(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const SendMsgReq = struct {
        sendID: []const u8,
        clientMsgID: ?[]const u8 = null,
        recvID: ?[]const u8 = null,
        groupID: ?[]const u8 = null,
        senderPlatformID: i16 = 1,
        senderNickname: ?[]const u8 = null,
        senderFaceUrl: ?[]const u8 = null,
        sessionType: i16,
        msgFrom: i16 = 100,
        contentType: i16,
        content: []const u8,
        options: struct {
            isHistory: bool = true,
            isPersistent: bool = true,
            isSenderSync: bool = true,
            isOfflinePush: bool = true,
            isUnreadCount: bool = true,
            isNotNotification: bool = false,
        } = .{},
        offlinePush: ?[]const u8 = null,
        atUserIDList: ?[]const u8 = null,
        ex: ?[]const u8 = null,
    };
    const req = ctx.bindJson(SendMsgReq) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    try helpers.ensureRequestUser(ctx, req.sendID);
    core.metricMessageSent();
    const session_type = switch (req.sessionType) {
        1 => message_mod.SessionType.single,
        2 => message_mod.SessionType.group,
        3 => message_mod.SessionType.notification,
        else => message_mod.SessionType.single,
    };
    const content_type = switch (req.contentType) {
        101 => message_mod.ContentType.text,
        102 => message_mod.ContentType.image,
        103 => message_mod.ContentType.audio,
        104 => message_mod.ContentType.video,
        105 => message_mod.ContentType.file,
        106 => message_mod.ContentType.at_text,
        107 => message_mod.ContentType.merge,
        108 => message_mod.ContentType.card,
        109 => message_mod.ContentType.location,
        110 => message_mod.ContentType.custom,
        111 => message_mod.ContentType.recall,
        113 => message_mod.ContentType.typing,
        114 => message_mod.ContentType.quote,
        115 => message_mod.ContentType.custom_face,
        116 => message_mod.ContentType.group_announcement,
        117 => message_mod.ContentType.group_call,
        1000 => message_mod.ContentType.system_notification,
        else => message_mod.ContentType.text,
    };
    const msg = message_mod.sendMessage(.{
        .send_id = req.sendID,
        .client_msg_id = req.clientMsgID,
        .recv_id = req.recvID orelse "",
        .group_id = req.groupID orelse "",
        .sender_platform_id = req.senderPlatformID,
        .sender_nickname = req.senderNickname orelse "",
        .sender_face_url = req.senderFaceUrl orelse "",
        .session_type = session_type,
        .msg_from = req.msgFrom,
        .content_type = content_type,
        .content = req.content,
        .options = .{
            .is_history = req.options.isHistory,
            .is_persistent = req.options.isPersistent,
            .is_sender_sync = req.options.isSenderSync,
            .is_offline_push = req.options.isOfflinePush,
            .is_unread_count = req.options.isUnreadCount,
            .is_not_notification = req.options.isNotNotification,
        },
        .offline_push = req.offlinePush,
        .at_user_id_list = req.atUserIDList,
        .ex = req.ex,
    }) catch |err| {
        return sendFail(ctx, core.ErrorCode.send_message, @errorName(err));
    };
    return sendOk(ctx, .{
        .serverMsgID = msg.server_msg_id,
        .clientMsgID = msg.client_msg_id,
        .sendTime = msg.send_time,
        .seq = msg.seq,
        .modify = null,
    });
}

pub fn handleSetConversationHasReadSeq(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const SetReq = struct {
        ownerUserID: []const u8,
        conversationID: []const u8,
        hasReadSeq: i64,
    };
    const req = ctx.bindJson(SetReq) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    try helpers.ensureRequestUser(ctx, req.ownerUserID);
    _ = conversation_mod.updateConversation(req.ownerUserID, req.conversationID, .{ .has_read_seq = req.hasReadSeq }) catch |err| {
        return sendFail(ctx, core.ErrorCode.set_conversation_has_read_seq, @errorName(err));
    };
    return sendOk(ctx, null);
}

pub fn handleUserClearAllMsg(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const ClearReq = struct {
        userID: []const u8,
    };
    const req = ctx.bindJson(ClearReq) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    try helpers.ensureRequestUser(ctx, req.userID);
    message_mod.clearAllMessages(req.userID) catch |err| {
        return sendFail(ctx, core.ErrorCode.user_clear_all_msg, @errorName(err));
    };
    return sendOk(ctx, null);
}
