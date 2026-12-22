// Domain handlers split from gateway/handlers.zig.
// Handler bodies are verbatim copies; routes live in ../handlers.zig.
// File: group.zig

const std = @import("std");
const core = @import("core");
const zmodu = @import("zmodu");
const http = zmodu.http;
const auth_mod = @import("../../auth/api.zig");
const group_mod = @import("../../group/api.zig");
const dto = @import("../dto.zig");
const sync_delta = @import("../sync_delta.zig");
const GatewayRoutes = @import("../handlers.zig").GatewayRoutes;
const helpers = @import("helpers.zig");
const sendOk = helpers.sendOk;
const sendFail = helpers.sendFail;
const getBearerToken = helpers.getBearerToken;

const MemberSyncJson = @TypeOf(dto.groupMemberToJson(@as(group_mod.GroupMember, undefined)));
const GroupSyncJson = @TypeOf(dto.groupToJson(@as(group_mod.Group, undefined)));

fn ensureGroupMember(ctx: *http.Context, group_id: []const u8) !void {
    const caller = helpers.getAuthenticatedUserID(ctx) orelse {
        try sendFail(ctx, 401, "Unauthorized");
        return error.Unauthorized;
    };
    if (group_mod.getMember(group_id, caller) == null) {
        try sendFail(ctx, core.ErrorCode.forbidden, "group membership required");
        return error.Forbidden;
    }
}

fn ensureGroupAdmin(ctx: *http.Context, group_id: []const u8) !void {
    const caller = helpers.getAuthenticatedUserID(ctx) orelse {
        try sendFail(ctx, 401, "Unauthorized");
        return error.Unauthorized;
    };
    const member = group_mod.getMember(group_id, caller);
    if (member == null or member.?.role_level > @backingInt(group_mod.MemberRole.admin)) {
        try sendFail(ctx, core.ErrorCode.forbidden, "group admin or owner required");
        return error.Forbidden;
    }
}

fn ensureGroupOwner(ctx: *http.Context, group_id: []const u8) !?[]const u8 {
    const caller = helpers.getAuthenticatedUserID(ctx) orelse {
        try sendFail(ctx, 401, "Unauthorized");
        return null;
    };
    const member = group_mod.getMember(group_id, caller);
    if (member == null or member.?.role_level != @backingInt(group_mod.MemberRole.owner)) {
        try sendFail(ctx, core.ErrorCode.forbidden, "group owner required");
        return null;
    }
    return caller;
}

pub fn handleCancelMuteGroup(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const CancelReq = struct {
        groupID: []const u8,
    };
    const req = ctx.bindJson(CancelReq) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    try ensureGroupAdmin(ctx, req.groupID);
    _ = group_mod.cancelMuteGroup(req.groupID) catch |err| {
        return sendFail(ctx, core.ErrorCode.cancel_mute_group, @errorName(err));
    };
    return sendOk(ctx, null);
}

pub fn handleCancelMuteGroupMember(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const CancelReq = struct {
        groupID: []const u8,
        userID: []const u8,
    };
    const req = ctx.bindJson(CancelReq) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    try ensureGroupAdmin(ctx, req.groupID);
    _ = group_mod.cancelMuteMember(req.groupID, req.userID) catch |err| {
        return sendFail(ctx, core.ErrorCode.cancel_mute_group_member, @errorName(err));
    };
    return sendOk(ctx, null);
}

pub fn handleCreateGroup(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const CreateReq = struct {
        groupID: ?[]const u8 = null,
        groupName: []const u8,
        notification: ?[]const u8 = null,
        introduction: ?[]const u8 = null,
        faceURL: ?[]const u8 = null,
        ex: ?[]const u8 = null,
        groupType: i16 = 1,
        needVerification: i16 = 0,
        creatorUserID: []const u8,
        memberUserIDs: ?[][]const u8 = null,
    };
    const req = ctx.bindJson(CreateReq) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    try helpers.ensureRequestUser(ctx, req.creatorUserID);
    const group_type = switch (req.groupType) {
        0 => group_mod.GroupType.working,
        2 => group_mod.GroupType.super,
        else => group_mod.GroupType.ordinary,
    };
    const group = group_mod.createGroup(.{
        .group_id = req.groupID,
        .group_name = req.groupName,
        .notification = req.notification orelse "",
        .introduction = req.introduction orelse "",
        .face_url = req.faceURL orelse "",
        .ex = req.ex orelse "",
        .group_type = group_type,
        .need_verification = req.needVerification,
        .creator_user_id = req.creatorUserID,
        .member_user_ids = req.memberUserIDs orelse &.{},
    }) catch |err| {
        return sendFail(ctx, core.ErrorCode.create_group, @errorName(err));
    };
    return sendOk(ctx, dto.groupToJson(group));
}

pub fn handleDeleteGroupRequestsFromUser(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const DelReq = struct {
        userID: []const u8,
        groupID: []const u8,
    };
    const req = ctx.bindJson(DelReq) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    try helpers.ensureRequestUser(ctx, req.userID);
    _ = group_mod.deleteGroupRequest(req.userID, req.groupID) catch |err| {
        return sendFail(ctx, core.ErrorCode.delete_group_requests_from_user, @errorName(err));
    };
    return sendOk(ctx, null);
}

pub fn handleDeleteGroupRequestsToGroup(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const DelReq = struct {
        userID: []const u8,
        groupID: []const u8,
    };
    const req = ctx.bindJson(DelReq) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    try helpers.ensureRequestUser(ctx, req.userID);
    _ = group_mod.deleteGroupRequest(req.userID, req.groupID) catch |err| {
        return sendFail(ctx, core.ErrorCode.delete_group_requests_to_group, @errorName(err));
    };
    return sendOk(ctx, null);
}

pub fn handleDismissGroup(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const DismissReq = struct {
        groupID: []const u8,
    };
    const req = ctx.bindJson(DismissReq) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    _ = (try ensureGroupOwner(ctx, req.groupID)) orelse return;
    _ = group_mod.dismissGroup(req.groupID) catch |err| {
        return sendFail(ctx, 500, @errorName(err));
    };
    return sendOk(ctx, null);
}

pub fn handleGetFullGroupMemberUserIDs(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const GetReq = struct {
        groupID: []const u8,
    };
    const req = ctx.bindJson(GetReq) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    try ensureGroupMember(ctx, req.groupID);
    const members = group_mod.getGroupMembers(req.groupID) catch |err| {
        return sendFail(ctx, core.ErrorCode.get_full_group_member_user_ids, @errorName(err));
    };
    var ids = std.ArrayList([]const u8).empty;
    defer ids.deinit(core.getAllocator());
    for (members) |m| {
        try ids.append(core.getAllocator(), m.user_id);
    }
    return sendOk(ctx, .{
        .version = helpers.syncVersion(),
        .versionID = helpers.sync_version_id,
        .equal = false,
        .userIDs = ids.items,
    });
}

pub fn handleGetFullJoinGroupIDs(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const GetReq = struct {
        userID: []const u8,
    };
    const req = ctx.bindJson(GetReq) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    try helpers.ensureRequestUser(ctx, req.userID);
    const groups = group_mod.getJoinedGroups(req.userID) catch |err| {
        return sendFail(ctx, core.ErrorCode.get_full_join_group_ids, @errorName(err));
    };
    var ids = std.ArrayList([]const u8).empty;
    defer ids.deinit(core.getAllocator());
    for (groups) |g| {
        try ids.append(core.getAllocator(), g.group_id);
    }
    return sendOk(ctx, .{
        .version = helpers.syncVersion(),
        .versionID = helpers.sync_version_id,
        .equal = false,
        .groupIDs = ids.items,
    });
}

pub fn handleGetGroupAbstractInfo(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const GetReq = struct {
        groupIDs: [][]const u8,
    };
    const req = ctx.bindJson(GetReq) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    const AbstractInfo = struct {
        groupID: []const u8,
        groupMemberNumber: u32,
        groupMemberListHash: u64,
    };
    var infos = std.ArrayList(AbstractInfo).empty;
    defer infos.deinit(core.getAllocator());
    for (req.groupIDs) |gid| {
        const group = group_mod.getGroup(gid);
        if (group == null) continue;
        var hash: u64 = 14695981039346656037; // FNV-1a 64 offset basis
        if (group_mod.getGroupMembers(gid)) |members| {
            for (members) |m| {
                for (m.user_id) |ch| {
                    hash ^= ch;
                    hash *%= 1099511628211;
                }
                hash ^= 0xff;
                hash *%= 1099511628211;
            }
        } else |_| {}
        try infos.append(core.getAllocator(), .{
            .groupID = group.?.group_id,
            .groupMemberNumber = group.?.member_count,
            .groupMemberListHash = hash,
        });
    }
    return sendOk(ctx, .{ .groupAbstractInfos = infos.items });
}

pub fn handleGetGroupMemberList(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const ListReq = struct {
        groupID: []const u8,
    };
    const req = ctx.bindJson(ListReq) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    try ensureGroupMember(ctx, req.groupID);
    // look_member_info gates member-list visibility:
    // 0 = everyone, 1 = group members only, 2 = admins/owner only.
    const group = group_mod.getGroup(req.groupID) orelse return sendFail(ctx, 404, "Group Not Found");
    if (group.look_member_info > 0) {
        const token = getBearerToken(ctx) orelse return sendFail(ctx, 401, "Unauthorized");
        const viewer = auth_mod.parseToken(token) catch return sendFail(ctx, 401, "Unauthorized");
        const member = group_mod.getMember(req.groupID, viewer.user_id);
        switch (group.look_member_info) {
            1 => {
                if (member == null) return sendFail(ctx, 403, "Group members only");
            },
            2 => {
                // member=100, admin=60, owner=20 — admin or owner required
                if (member == null or member.?.role_level > 60) return sendFail(ctx, 403, "Group admins only");
            },
            else => {},
        }
    }
    const members = group_mod.getGroupMembers(req.groupID) catch |err| {
        return sendFail(ctx, core.ErrorCode.get_group_member_list, @errorName(err));
    };
    {
        var members_json = std.ArrayList(@TypeOf(dto.groupMemberToJson(members[0]))).empty;
        defer members_json.deinit(core.getAllocator());
        for (members) |m| {
            try members_json.append(core.getAllocator(), dto.groupMemberToJson(m));
        }
        return sendOk(ctx, .{ .total = members_json.items.len, .members = members_json.items });
    }
}

pub fn handleGetGroupMemberUserIDs(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const GetReq = struct {
        groupID: []const u8,
    };
    const req = ctx.bindJson(GetReq) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    try ensureGroupMember(ctx, req.groupID);
    const members = group_mod.getGroupMembers(req.groupID) catch |err| {
        return sendFail(ctx, core.ErrorCode.get_group_member_user_ids, @errorName(err));
    };
    var user_ids = std.ArrayList([]const u8).empty;
    defer user_ids.deinit(core.getAllocator());
    for (members) |m| {
        try user_ids.append(core.getAllocator(), m.user_id);
    }
    return sendOk(ctx, .{ .userIDs = user_ids.items });
}

pub fn handleGetGroupMembersInfo(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const GetReq = struct {
        groupID: []const u8,
        userIDs: [][]const u8,
    };
    const req = ctx.bindJson(GetReq) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    try ensureGroupMember(ctx, req.groupID);
    var members = std.ArrayList(group_mod.GroupMember).empty;
    defer members.deinit(core.getAllocator());
    for (req.userIDs) |uid| {
        if (group_mod.getMember(req.groupID, uid)) |m| {
            try members.append(core.getAllocator(), m);
        }
    }
    return sendOk(ctx, .{ .members = members.items });
}

pub fn handleGetGroupUsersReqApplicationList(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const ListReq = struct {
        groupID: []const u8,
    };
    const req = ctx.bindJson(ListReq) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    try ensureGroupAdmin(ctx, req.groupID);
    const requests = group_mod.getGroupUsersReqApplicationList(req.groupID) catch |err| {
        return sendFail(ctx, core.ErrorCode.get_group_users_req_application_list, @errorName(err));
    };
    {
        var reqs_json = std.ArrayList(@TypeOf(dto.groupRequestToJson(requests[0]))).empty;
        defer reqs_json.deinit(core.getAllocator());
        for (requests) |r| {
            try reqs_json.append(core.getAllocator(), dto.groupRequestToJson(r));
        }
        return sendOk(ctx, .{ .total = reqs_json.items.len, .groupRequests = reqs_json.items });
    }
}

pub fn handleGetGroups(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const GetReq = struct {
        groupIDs: [][]const u8,
    };
    const req = ctx.bindJson(GetReq) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    var groups_json = std.ArrayList(@TypeOf(dto.groupToJson(@as(group_mod.Group, undefined)))).empty;
    defer groups_json.deinit(core.getAllocator());
    for (req.groupIDs) |gid| {
        if (group_mod.getGroup(gid)) |g| {
            try groups_json.append(core.getAllocator(), dto.groupToJson(g));
        }
    }
    // Go GetGroupsInfoResp: { groupInfos: [...] }
    return sendOk(ctx, .{ .groupInfos = groups_json.items });
}

pub fn handleGetGroupsInfo(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const GetReq = struct {
        groupIDs: [][]const u8,
    };
    const req = ctx.bindJson(GetReq) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    var groups_json = std.ArrayList(@TypeOf(dto.groupToJson(@as(group_mod.Group, undefined)))).empty;
    defer groups_json.deinit(core.getAllocator());
    for (req.groupIDs) |gid| {
        if (group_mod.getGroup(gid)) |g| {
            try groups_json.append(core.getAllocator(), dto.groupToJson(g));
        }
    }
    return sendOk(ctx, .{ .groupInfos = groups_json.items });
}

pub fn handleGetIncrementalGroupMembers(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const IncReq = struct {
        groupID: []const u8,
        sinceTimestamp: i64 = 0,
        version: u64 = 0,
        versionID: ?[]const u8 = null,
    };
    const req = ctx.bindJson(IncReq) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    try ensureGroupMember(ctx, req.groupID);
    const delta = sync_delta.get("group_member", req.groupID, req.version, req.versionID orelse "") catch |err| {
        return sendFail(ctx, core.ErrorCode.get_incremental_group_members, @errorName(err));
    };
    const members = group_mod.getGroupMembers(req.groupID) catch |err| {
        return sendFail(ctx, core.ErrorCode.get_incremental_group_members, @errorName(err));
    };
    const MemberJson = @TypeOf(dto.groupMemberToJson(members[0]));
    const GroupJson = @TypeOf(dto.groupToJson(@as(group_mod.Group, undefined)));
    const group_row = group_mod.getGroup(req.groupID);
    const group_json: ?GroupJson = if ((delta.full or delta.group_changed) and group_row != null)
        dto.groupToJson(group_row.?)
    else
        null;
    var all_json = std.ArrayList(MemberJson).empty;
    defer all_json.deinit(core.getAllocator());
    for (members) |m| try all_json.append(core.getAllocator(), dto.groupMemberToJson(m));
    if (delta.full) {
        return sendOk(ctx, .{
            .version = delta.version,
            .versionID = delta.version_id,
            .full = true,
            .delete = &[_][]const u8{},
            .insert = &[_]MemberJson{},
            .update = &[_]MemberJson{},
            .sortVersion = delta.sort_version,
            .members = all_json.items,
            .group = group_json,
        });
    }

    var states = std.StringHashMap(i16).init(core.getAllocator());
    defer states.deinit();
    var deletes = std.ArrayList([]const u8).empty;
    defer deletes.deinit(core.getAllocator());
    for (delta.changes) |ch| {
        try states.put(ch.entity_id, ch.state);
        if (ch.state == 2) try deletes.append(core.getAllocator(), ch.entity_id);
    }
    var inserts = std.ArrayList(MemberJson).empty;
    defer inserts.deinit(core.getAllocator());
    var updates = std.ArrayList(MemberJson).empty;
    defer updates.deinit(core.getAllocator());
    for (members) |m| {
        const state = states.get(m.user_id) orelse continue;
        if (state == 2) continue;
        if (state == 1) try inserts.append(core.getAllocator(), dto.groupMemberToJson(m)) else try updates.append(core.getAllocator(), dto.groupMemberToJson(m));
    }
    return sendOk(ctx, .{
        .version = delta.version,
        .versionID = delta.version_id,
        .full = false,
        .delete = deletes.items,
        .insert = inserts.items,
        .update = updates.items,
        .sortVersion = delta.sort_version,
        .members = updates.items,
        .group = group_json,
    });
}

fn buildMemberSyncJson(group_id: []const u8, req_version: u64, req_version_id: []const u8) ![]u8 {
    const allocator = core.getAllocator();
    const delta = try sync_delta.get("group_member", group_id, req_version, req_version_id);
    const members = try group_mod.getGroupMembers(group_id);
    const group_row = group_mod.getGroup(group_id);
    const group_json: ?GroupSyncJson = if ((delta.full or delta.group_changed) and group_row != null) dto.groupToJson(group_row.?) else null;

    var all_json = std.ArrayList(MemberSyncJson).empty;
    defer all_json.deinit(allocator);
    for (members) |m| try all_json.append(allocator, dto.groupMemberToJson(m));
    var inserts = std.ArrayList(MemberSyncJson).empty;
    defer inserts.deinit(allocator);
    var updates = std.ArrayList(MemberSyncJson).empty;
    defer updates.deinit(allocator);
    var deletes = std.ArrayList([]const u8).empty;
    defer deletes.deinit(allocator);
    if (!delta.full) {
        var states = std.StringHashMap(i16).init(allocator);
        defer states.deinit();
        for (delta.changes) |ch| {
            try states.put(ch.entity_id, ch.state);
            if (ch.state == 2) try deletes.append(allocator, ch.entity_id);
        }
        for (members) |m| {
            const state = states.get(m.user_id) orelse continue;
            if (state == 2) continue;
            if (state == 1) try inserts.append(allocator, dto.groupMemberToJson(m)) else try updates.append(allocator, dto.groupMemberToJson(m));
        }
    }

    const Resp = struct {
        version: u64,
        versionID: []const u8,
        full: bool,
        delete: []const []const u8,
        insert: []const MemberSyncJson,
        update: []const MemberSyncJson,
        sortVersion: u64,
        members: []const MemberSyncJson,
        group: ?GroupSyncJson,
    };
    return std.json.Stringify.valueAlloc(allocator, Resp{
        .version = delta.version,
        .versionID = delta.version_id,
        .full = delta.full,
        .delete = deletes.items,
        .insert = inserts.items,
        .update = updates.items,
        .sortVersion = delta.sort_version,
        .members = if (delta.full) all_json.items else updates.items,
        .group = group_json,
    }, .{});
}

pub fn handleGetIncrementalGroupMembersBatch(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const BatchItem = struct {
        groupID: []const u8,
        version: u64 = 0,
        versionID: ?[]const u8 = null,
    };
    const IncReq = struct {
        userID: ?[]const u8 = null,
        reqList: ?[]const BatchItem = null,
        groupIDs: ?[][]const u8 = null,
        sinceTimestamp: i64 = 0,
        version: u64 = 0,
        versionID: ?[]const u8 = null,
    };
    const req = ctx.bindJson(IncReq) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    if (req.userID) |uid| try helpers.ensureRequestUser(ctx, uid);

    const allocator = core.getAllocator();
    if (req.reqList) |items| {
        var json = std.ArrayList(u8).empty;
        defer json.deinit(allocator);
        try json.appendSlice(allocator, "{\"respList\":{");
        for (items, 0..) |item, i| {
            try ensureGroupMember(ctx, item.groupID);
            if (i > 0) try json.append(allocator, ',');
            try json.append(allocator, '"');
            try helpers.appendEscapedString(allocator, &json, item.groupID);
            try json.appendSlice(allocator, "\":");
            const entry = buildMemberSyncJson(item.groupID, item.version, item.versionID orelse "") catch |err| {
                return sendFail(ctx, core.ErrorCode.get_incremental_group_members, @errorName(err));
            };
            defer allocator.free(entry);
            try json.appendSlice(allocator, entry);
        }
        try json.appendSlice(allocator, "}}");
        return helpers.sendOkDataJson(ctx, json.items);
    }

    const group_ids = req.groupIDs orelse return sendFail(ctx, 400, "reqList or groupIDs required");
    for (group_ids) |gid| try ensureGroupMember(ctx, gid);
    var all_members = std.ArrayList(group_mod.GroupMember).empty;
    defer all_members.deinit(allocator);
    const batched_members: []const group_mod.GroupMember = group_mod.getMembersByGroupIds(allocator, group_ids) catch &[_]group_mod.GroupMember{};
    var member_buckets = std.StringHashMap(std.ArrayList(group_mod.GroupMember)).init(allocator);
    defer {
        var bucket_it = member_buckets.iterator();
        while (bucket_it.next()) |entry| entry.value_ptr.deinit(allocator);
        member_buckets.deinit();
    }
    for (batched_members) |m| {
        const entry = try member_buckets.getOrPut(m.group_id);
        if (!entry.found_existing) entry.value_ptr.* = std.ArrayList(group_mod.GroupMember).empty;
        try entry.value_ptr.append(allocator, m);
    }
    for (group_ids) |gid| {
        if (member_buckets.get(gid)) |members| {
            try all_members.appendSlice(allocator, members.items);
        }
    }
    return sendOk(ctx, .{
        .version = helpers.syncVersion(),
        .versionID = helpers.sync_version_id,
        .full = true,
        .delete = &[_][]const u8{},
        .insert = &[_]group_mod.GroupMember{},
        .update = &[_]group_mod.GroupMember{},
        .members = all_members.items,
    });
}

pub fn handleGetIncrementalJoinGroups(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const IncReq = struct {
        userID: []const u8,
        sinceTimestamp: i64 = 0,
        version: u64 = 0,
        versionID: ?[]const u8 = null,
    };
    const req = ctx.bindJson(IncReq) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    try helpers.ensureRequestUser(ctx, req.userID);
    const delta = sync_delta.get("join_group", req.userID, req.version, req.versionID orelse "") catch |err| {
        return sendFail(ctx, core.ErrorCode.get_incremental_join_groups, @errorName(err));
    };
    const groups = group_mod.getJoinedGroups(req.userID) catch |err| {
        return sendFail(ctx, core.ErrorCode.get_incremental_join_groups, @errorName(err));
    };
    const GroupJson = @TypeOf(dto.groupToJson(groups[0]));
    var all_json = std.ArrayList(GroupJson).empty;
    defer all_json.deinit(core.getAllocator());
    for (groups) |g| try all_json.append(core.getAllocator(), dto.groupToJson(g));
    if (delta.full) {
        return sendOk(ctx, .{
            .version = delta.version,
            .versionID = delta.version_id,
            .full = true,
            .delete = &[_][]const u8{},
            .insert = &[_]GroupJson{},
            .update = &[_]GroupJson{},
            .sortVersion = delta.sort_version,
            .groups = all_json.items,
        });
    }

    var states = std.StringHashMap(i16).init(core.getAllocator());
    defer states.deinit();
    var deletes = std.ArrayList([]const u8).empty;
    defer deletes.deinit(core.getAllocator());
    for (delta.changes) |ch| {
        try states.put(ch.entity_id, ch.state);
        if (ch.state == 2) try deletes.append(core.getAllocator(), ch.entity_id);
    }
    var inserts = std.ArrayList(GroupJson).empty;
    defer inserts.deinit(core.getAllocator());
    var updates = std.ArrayList(GroupJson).empty;
    defer updates.deinit(core.getAllocator());
    for (groups) |g| {
        const state = states.get(g.group_id) orelse continue;
        if (state == 2) continue;
        if (state == 1) try inserts.append(core.getAllocator(), dto.groupToJson(g)) else try updates.append(core.getAllocator(), dto.groupToJson(g));
    }
    return sendOk(ctx, .{
        .version = delta.version,
        .versionID = delta.version_id,
        .full = false,
        .delete = deletes.items,
        .insert = inserts.items,
        .update = updates.items,
        .sortVersion = delta.sort_version,
        .groups = updates.items,
    });
}

pub fn handleGetJoinedGroupList(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const ListReq = struct {
        userID: ?[]const u8 = null,
        fromUserID: ?[]const u8 = null,
    };
    const req = ctx.bindJson(ListReq) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    // Upstream GetJoinedGroupListReq carries `fromUserID`; legacy zim used `userID`.
    const user_id = req.fromUserID orelse req.userID orelse return sendFail(ctx, 400, "fromUserID required");
    try helpers.ensureRequestUser(ctx, user_id);
    const groups = group_mod.getJoinedGroups(user_id) catch |err| {
        return sendFail(ctx, core.ErrorCode.get_joined_group_list, @errorName(err));
    };
    {
        var groups_json = std.ArrayList(@TypeOf(dto.groupToJson(groups[0]))).empty;
        defer groups_json.deinit(core.getAllocator());
        for (groups) |g| {
            try groups_json.append(core.getAllocator(), dto.groupToJson(g));
        }
        return sendOk(ctx, .{ .total = groups_json.items.len, .groups = groups_json.items });
    }
}

pub fn handleGetRecvGroupApplications(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const ListReq = struct {
        userID: []const u8,
    };
    const req = ctx.bindJson(ListReq) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    try helpers.ensureRequestUser(ctx, req.userID);
    const requests = group_mod.getRecvGroupApplications(req.userID) catch |err| {
        return sendFail(ctx, core.ErrorCode.get_recv_group_applications, @errorName(err));
    };
    {
        var reqs_json = std.ArrayList(@TypeOf(dto.groupRequestToJson(requests[0]))).empty;
        defer reqs_json.deinit(core.getAllocator());
        for (requests) |r| {
            try reqs_json.append(core.getAllocator(), dto.groupRequestToJson(r));
        }
        return sendOk(ctx, .{ .total = reqs_json.items.len, .groupRequests = reqs_json.items });
    }
}

pub fn handleGetSpecifiedUserGroupRequestInfo(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const GetReq = struct {
        userID: []const u8,
        groupID: []const u8,
    };
    const req = ctx.bindJson(GetReq) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    try helpers.ensureRequestUser(ctx, req.userID);
    const req_info = group_mod.getSpecifiedUserGroupRequestInfo(req.userID, req.groupID) catch |err| {
        return sendFail(ctx, core.ErrorCode.get_specified_user_group_request_info, @errorName(err));
    };
    return sendOk(ctx, dto.groupRequestToJson(req_info.?));
}

pub fn handleGetUserReqGroupApplications(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const ListReq = struct {
        userID: []const u8,
    };
    const req = ctx.bindJson(ListReq) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    try helpers.ensureRequestUser(ctx, req.userID);
    const requests = group_mod.getUserReqGroupApplications(req.userID) catch |err| {
        return sendFail(ctx, core.ErrorCode.get_user_req_group_applications, @errorName(err));
    };
    {
        var reqs_json = std.ArrayList(@TypeOf(dto.groupRequestToJson(requests[0]))).empty;
        defer reqs_json.deinit(core.getAllocator());
        for (requests) |r| {
            try reqs_json.append(core.getAllocator(), dto.groupRequestToJson(r));
        }
        return sendOk(ctx, .{ .total = reqs_json.items.len, .groupRequests = reqs_json.items });
    }
}

pub fn handleGroupApplicationResponse(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const RespReq = struct {
        userID: []const u8,
        groupID: []const u8,
        handledMsg: []const u8 = "",
        handleResult: i16,
    };
    const req = ctx.bindJson(RespReq) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    const token = getBearerToken(ctx) orelse return sendFail(ctx, 401, "Unauthorized");
    const token_info = auth_mod.parseToken(token) catch return sendFail(ctx, 401, "Unauthorized");
    _ = group_mod.respondGroupRequest(req.userID, req.groupID, req.handledMsg, req.handleResult == 1, token_info.user_id) catch |err| {
        return sendFail(ctx, core.ErrorCode.group_application_response, @errorName(err));
    };
    return sendOk(ctx, null);
}

pub fn handleInviteToGroup(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const InviteReq = struct {
        groupID: []const u8,
        invitedUserIDs: [][]const u8,
        reason: []const u8 = "",
    };
    const req = ctx.bindJson(InviteReq) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    try ensureGroupAdmin(ctx, req.groupID);
    // Batch-invite in one transaction: partial failures roll back the whole invite.
    group_mod.addMembers(req.groupID, req.invitedUserIDs, "") catch |err| {
        return sendFail(ctx, core.ErrorCode.invite_to_group, @errorName(err));
    };
    return sendOk(ctx, null);
}

pub fn handleJoinGroup(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const JoinReq = struct {
        userID: []const u8,
        groupID: []const u8,
        reqMsg: []const u8 = "",
    };
    const req = ctx.bindJson(JoinReq) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    try helpers.ensureRequestUser(ctx, req.userID);
    group_mod.joinGroup(req.userID, req.groupID, req.reqMsg) catch |err| {
        return sendFail(ctx, core.ErrorCode.join_group, @errorName(err));
    };
    return sendOk(ctx, null);
}

pub fn handleKickFromGroup(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const KickReq = struct {
        groupID: []const u8,
        kickedUserIDs: [][]const u8,
        reason: []const u8 = "",
    };
    const req = ctx.bindJson(KickReq) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    try ensureGroupAdmin(ctx, req.groupID);
    for (req.kickedUserIDs) |uid| {
        _ = group_mod.kickMember(req.groupID, uid) catch |err| {
            return sendFail(ctx, core.ErrorCode.kick_from_group, @errorName(err));
        };
    }
    return sendOk(ctx, null);
}

pub fn handleMuteGroup(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const MuteReq = struct {
        groupID: []const u8,
    };
    const req = ctx.bindJson(MuteReq) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    try ensureGroupAdmin(ctx, req.groupID);
    _ = group_mod.muteGroup(req.groupID) catch |err| {
        return sendFail(ctx, core.ErrorCode.mute_group, @errorName(err));
    };
    return sendOk(ctx, null);
}

pub fn handleMuteGroupMember(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const MuteReq = struct {
        groupID: []const u8,
        userID: []const u8,
        mutedSeconds: i64 = 3600,
    };
    const req = ctx.bindJson(MuteReq) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    try ensureGroupAdmin(ctx, req.groupID);
    const mute_end = core.unixNowSeconds() + req.mutedSeconds;
    _ = group_mod.muteMember(req.groupID, req.userID, mute_end) catch |err| {
        return sendFail(ctx, core.ErrorCode.mute_group_member, @errorName(err));
    };
    return sendOk(ctx, null);
}

pub fn handleQuitGroup(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const QuitReq = struct {
        groupID: []const u8,
        userID: []const u8,
    };
    const req = ctx.bindJson(QuitReq) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    try helpers.ensureRequestUser(ctx, req.userID);
    _ = group_mod.removeMember(req.groupID, req.userID) catch |err| {
        return sendFail(ctx, core.ErrorCode.quit_group, @errorName(err));
    };
    return sendOk(ctx, null);
}

pub fn handleSetGroupInfo(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const SetReq = struct {
        groupID: []const u8,
        groupName: ?[]const u8 = null,
        notification: ?[]const u8 = null,
        introduction: ?[]const u8 = null,
        faceURL: ?[]const u8 = null,
    };
    const req = ctx.bindJson(SetReq) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    try ensureGroupAdmin(ctx, req.groupID);
    _ = group_mod.setGroupInfo(req.groupID, req.groupName, req.notification, req.introduction, req.faceURL) catch |err| {
        return sendFail(ctx, core.ErrorCode.set_group_info, @errorName(err));
    };
    return sendOk(ctx, null);
}

pub fn handleSetGroupInfoEx(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const SetReq = struct {
        groupID: []const u8,
        ex: []const u8,
    };
    const req = ctx.bindJson(SetReq) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    try ensureGroupAdmin(ctx, req.groupID);
    _ = group_mod.setGroupInfoEx(req.groupID, req.ex) catch |err| {
        return sendFail(ctx, core.ErrorCode.set_group_info_ex, @errorName(err));
    };
    return sendOk(ctx, null);
}

pub fn handleSetGroupMemberInfo(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const SetReq = struct {
        groupID: []const u8,
        userID: []const u8,
        nickname: ?[]const u8 = null,
        faceURL: ?[]const u8 = null,
        roleLevel: ?i16 = null,
        ex: ?[]const u8 = null,
    };
    const req = ctx.bindJson(SetReq) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    try ensureGroupAdmin(ctx, req.groupID);
    _ = group_mod.setGroupMemberInfo(req.groupID, req.userID, req.nickname, req.faceURL, req.roleLevel, req.ex) catch |err| {
        return sendFail(ctx, core.ErrorCode.set_group_member_info, @errorName(err));
    };
    return sendOk(ctx, null);
}

pub fn handleTransferGroup(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const TransferReq = struct {
        groupID: []const u8,
        oldOwnerUserID: []const u8,
        newOwnerUserID: []const u8,
    };
    const req = ctx.bindJson(TransferReq) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    const caller = (try ensureGroupOwner(ctx, req.groupID)) orelse return;
    if (!std.mem.eql(u8, caller, req.oldOwnerUserID)) {
        return sendFail(ctx, core.ErrorCode.forbidden, "old owner does not match caller");
    }
    // Atomic transfer (validated + transactional) — a mid-transfer failure
    // never leaves the group without an owner.
    group_mod.transferOwner(req.groupID, req.oldOwnerUserID, req.newOwnerUserID) catch |err| {
        return sendFail(ctx, core.ErrorCode.transfer_group_owner, @errorName(err));
    };
    return sendOk(ctx, null);
}

pub fn handleGetGroupApplicationUnheandledCount(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const CountReq = struct {
        userID: []const u8,
    };
    const req = ctx.bindJson(CountReq) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    try helpers.ensureRequestUser(ctx, req.userID);
    const requests = group_mod.getRecvGroupApplications(req.userID) catch |err| {
        return sendFail(ctx, core.ErrorCode.get_group_application_unhandled_count, @errorName(err));
    };
    var count: usize = 0;
    for (requests) |r| {
        if (r.handle_result == 0) count += 1;
    }
    return sendOk(ctx, .{ .count = count });
}
