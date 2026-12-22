pub const GroupSendGuard = @import("persistence.zig").GroupSendGuard;
pub const GroupWithCount = @import("persistence.zig").GroupWithCount;
const std = @import("std");
const core = @import("core");
const event_bus_mod = @import("../event_bus/api.zig");
const webhook = @import("../third/webhook/webhook.zig");
const model = @import("model.zig");
const notify = @import("notification/notify.zig");
const persistence = @import("persistence.zig");
const zent = @import("zent");
const zent_db = @import("../../zent_db.zig");

pub const GroupService = struct {
    allocator: std.mem.Allocator,
    pers: persistence.GroupPersistence,

    pub fn init(allocator: std.mem.Allocator, db: *@import("../db_postgres/service.zig").PostgresClient) GroupService {
        return GroupService{
            .allocator = allocator,
            .pers = persistence.GroupPersistence.init(allocator, db),
        };
    }

    pub fn deinit(self: *GroupService) void {
        self.pers.deinit();
    }

    pub fn createGroup(self: *GroupService, input: model.GroupCreateInput) !model.Group {
        const wh_payload = try std.json.Stringify.valueAlloc(core.getAllocator(), .{
            .groupID = input.group_id orelse "",
            .groupName = input.group_name,
            .creatorUserID = input.creator_user_id,
            .memberCount = input.member_user_ids.len,
        }, .{});
        defer core.getAllocator().free(wh_payload);
        try webhook.callBefore("before_create_group", wh_payload);

        const group = try self.pers.create(input);

        const eb = event_bus_mod.getEventBus();
        const payload = try std.fmt.allocPrint(core.getAllocator(), "{{\"group_id\":\"{s}\",\"name\":\"{s}\",\"creator\":\"{s}\"}}", .{ group.group_id, group.group_name, group.creator_user_id });
        defer core.getAllocator().free(payload);
        eb.emit(.group_created, "group", payload);

        return group;
    }

    pub fn getGroup(self: *GroupService, group_id: []const u8) ?model.Group {
        return self.pers.get(group_id);
    }

    pub fn getGroupWithMemberCount(self: *GroupService, group_id: []const u8) ?persistence.GroupWithCount {
        return self.pers.getWithMemberCount(group_id);
    }

    pub fn getGroupMembers(self: *GroupService, group_id: []const u8) ![]model.GroupMember {
        return self.pers.getMembers(core.getAllocator(), group_id);
    }

    pub fn getGroupsByIds(self: *GroupService, ids: []const []const u8) ![]model.Group {
        return self.pers.getGroupsByIds(ids);
    }

    pub fn getMembersByGroupIds(self: *GroupService, allocator: std.mem.Allocator, group_ids: []const []const u8) ![]model.GroupMember {
        _ = allocator;
        return self.pers.getMembersByGroupIds(core.getAllocator(), group_ids);
    }

    pub fn getMemberIds(self: *GroupService, group_id: []const u8) ![]const []const u8 {
        return self.pers.getMemberIds(group_id);
    }

    pub fn sendGuard(self: *GroupService, group_id: []const u8, user_id: []const u8) persistence.GroupSendGuard {
        return self.pers.sendGuard(group_id, user_id);
    }

    pub fn getGroupMembersSince(self: *GroupService, group_id: []const u8, since: i64) ![]model.GroupMember {
        return self.pers.getMembersSince(core.getAllocator(), group_id, since);
    }

    pub fn addMember(self: *GroupService, group_id: []const u8, user_id: []const u8, inviter: []const u8) !void {
        const wh_payload = try std.fmt.allocPrint(core.getAllocator(), "{{\"groupID\":\"{s}\",\"userID\":\"{s}\",\"inviterUserID\":\"{s}\"}}", .{ group_id, user_id, inviter });
        defer core.getAllocator().free(wh_payload);
        try webhook.callBefore("before_members_join_group", wh_payload);

        try self.pers.addMember(group_id, user_id, inviter);
        const eb = event_bus_mod.getEventBus();
        const payload = try std.fmt.allocPrint(core.getAllocator(), "{{\"group_id\":\"{s}\",\"user_id\":\"{s}\"}}", .{ group_id, user_id });
        defer core.getAllocator().free(payload);
        eb.emit(.group_member_joined, "group", payload);
    }

    /// Batch-invite members in one transaction: all rows commit or none do.
    pub fn addMembers(self: *GroupService, group_id: []const u8, user_ids: []const []const u8, inviter: []const u8) !void {
        if (user_ids.len == 0) return;
        const wh_payload = try std.json.Stringify.valueAlloc(core.getAllocator(), .{
            .groupID = group_id,
            .invitedUserIDs = user_ids,
            .inviterUserID = inviter,
        }, .{});
        defer core.getAllocator().free(wh_payload);
        try webhook.callBefore("before_invite_join_group", wh_payload);

        if (zent_db.getDriver()) |drv| {
            var ztx = try zent.codegen.beginTxFromDriver(zent_db.schema_infos, drv, zent_db.getAllocator());
            defer ztx.deinit();
            errdefer ztx.rollback() catch {};
            const adapter = zent_db.LegacyExecAdapter{ .drv = ztx.tx, .alloc = self.pers.allocator };
            try self.pers.addMembersTx(&adapter, group_id, user_ids, inviter);
            try ztx.commit();
        } else {
            var tx = try self.pers.db.begin();
            errdefer tx.rollback();
            try self.pers.addMembersTx(&tx, group_id, user_ids, inviter);
            try tx.commit();
        }
        // Events fire after the commit; each payload is freed immediately.
        for (user_ids) |uid| {
            const eb = event_bus_mod.getEventBus();
            const payload = std.fmt.allocPrint(core.getAllocator(), "{{\"group_id\":\"{s}\",\"user_id\":\"{s}\"}}", .{ group_id, uid }) catch continue;
            eb.emit(.group_member_joined, "group", payload);
            core.getAllocator().free(payload);
        }
    }

    pub fn removeMember(self: *GroupService, group_id: []const u8, user_id: []const u8) !bool {
        const wh_payload = try std.fmt.allocPrint(core.getAllocator(), "{{\"groupID\":\"{s}\",\"userID\":\"{s}\"}}", .{ group_id, user_id });
        defer core.getAllocator().free(wh_payload);
        try webhook.callBefore("before_quit_group", wh_payload);

        const result = try self.pers.removeMember(group_id, user_id);
        if (result) {
            const eb = event_bus_mod.getEventBus();
            const payload = try std.fmt.allocPrint(core.getAllocator(), "{{\"group_id\":\"{s}\",\"user_id\":\"{s}\"}}", .{ group_id, user_id });
            defer core.getAllocator().free(payload);
            eb.emit(.group_member_left, "group", payload);
        }
        return result;
    }

    /// Admin/owner kick: same membership removal as quit, but the event
    /// carries `kicked:true` so notification fan-out sends the 1508
    /// member-kicked tip (with kickedUserIDList) instead of 1504 quit.
    /// The before-webhook keeps the pre-existing quit name (the kick
    /// handler historically funnelled through removeMember).
    pub fn kickMember(self: *GroupService, group_id: []const u8, user_id: []const u8) !bool {
        const wh_payload = try std.fmt.allocPrint(core.getAllocator(), "{{\"groupID\":\"{s}\",\"userID\":\"{s}\"}}", .{ group_id, user_id });
        defer core.getAllocator().free(wh_payload);
        try webhook.callBefore("before_quit_group", wh_payload);

        const result = try self.pers.removeMember(group_id, user_id);
        if (result) {
            const eb = event_bus_mod.getEventBus();
            const payload = try std.fmt.allocPrint(core.getAllocator(), "{{\"group_id\":\"{s}\",\"user_id\":\"{s}\",\"kicked\":true}}", .{ group_id, user_id });
            defer core.getAllocator().free(payload);
            eb.emit(.group_member_left, "group", payload);
        }
        return result;
    }

    pub fn setMemberRole(self: *GroupService, group_id: []const u8, user_id: []const u8, role: model.MemberRole) !bool {
        const result = try self.pers.setMemberRole(group_id, user_id, role);
        if (result) {
            const eb = event_bus_mod.getEventBus();
            const payload = try std.fmt.allocPrint(core.getAllocator(), "{{\"group_id\":\"{s}\",\"user_id\":\"{s}\",\"role\":{}}}", .{ group_id, user_id, @backingInt(role) });
            defer core.getAllocator().free(payload);
            eb.emit(.group_member_role_changed, "group", payload);
        }
        return result;
    }

    /// Transfer ownership atomically with validation: only the current owner
    /// may transfer, the new owner must be an existing member.
    pub fn transferOwner(self: *GroupService, group_id: []const u8, old_owner: []const u8, new_owner: []const u8) !void {
        if (std.mem.eql(u8, old_owner, new_owner)) return error.SameUser;
        const wh_payload = try std.fmt.allocPrint(core.getAllocator(), "{{\"groupID\":\"{s}\",\"oldOwnerUserID\":\"{s}\",\"newOwnerUserID\":\"{s}\"}}", .{ group_id, old_owner, new_owner });
        defer core.getAllocator().free(wh_payload);
        try webhook.callBefore("before_transfer_group_owner", wh_payload);
        const old = self.pers.getMember(group_id, old_owner) orelse return error.NotGroupMember;
        if (old.role_level != @backingInt(model.MemberRole.owner)) return error.NotOwner;
        _ = self.pers.getMember(group_id, new_owner) orelse return error.NewOwnerNotMember;

        if (zent_db.getDriver()) |drv| {
            var ztx = try zent.codegen.beginTxFromDriver(zent_db.schema_infos, drv, zent_db.getAllocator());
            defer ztx.deinit();
            errdefer ztx.rollback() catch {};
            const adapter = zent_db.LegacyExecAdapter{ .drv = ztx.tx, .alloc = self.pers.allocator };
            try self.pers.transferOwnerTx(&adapter, group_id, old_owner, new_owner);
            try ztx.commit();
        } else {
            var tx = try self.pers.db.begin();
            errdefer tx.rollback();
            try self.pers.transferOwnerTx(&tx, group_id, old_owner, new_owner);
            try tx.commit();
        }

        // Role-change events fire after the commit.
        const eb = event_bus_mod.getEventBus();
        inline for (.{ .{ old_owner, @backingInt(model.MemberRole.member) }, .{ new_owner, @backingInt(model.MemberRole.owner) } }) |pair| {
            const payload = try std.fmt.allocPrint(core.getAllocator(), "{{\"group_id\":\"{s}\",\"user_id\":\"{s}\",\"role\":{d}}}", .{ group_id, pair[0], pair[1] });
            eb.emit(.group_member_role_changed, "group", payload);
            core.getAllocator().free(payload);
        }
    }

    pub fn dismissGroup(self: *GroupService, group_id: []const u8) !bool {
        const wh_payload = try std.fmt.allocPrint(core.getAllocator(), "{{\"groupID\":\"{s}\"}}", .{group_id});
        defer core.getAllocator().free(wh_payload);
        try webhook.callBefore("before_dismiss_group", wh_payload);

        // Snapshot members BEFORE the dismiss transaction deletes them:
        // the 1511 tip fan-out needs the ex-member list (nobody is a
        // member anymore once the event fires).
        const members_before = self.pers.getMembers(core.getAllocator(), group_id) catch &[_]model.GroupMember{};
        defer {
            for (members_before) |m| {
                const a = core.getAllocator();
                a.free(m.group_id);
                a.free(m.user_id);
                a.free(m.nickname);
                a.free(m.face_url);
                a.free(m.inviter_user_id);
                a.free(m.operator_user_id);
                a.free(m.ex);
            }
            if (members_before.len > 0) core.getAllocator().free(members_before);
        }

        const result = self.pers.dismiss(group_id);
        if (result) {
            const eb = event_bus_mod.getEventBus();
            var member_ids = std.ArrayList([]const u8).empty;
            defer member_ids.deinit(core.getAllocator());
            for (members_before) |m| member_ids.append(core.getAllocator(), m.user_id) catch {};
            const payload = std.json.Stringify.valueAlloc(core.getAllocator(), .{
                .group_id = group_id,
                .members = member_ids.items,
            }, .{}) catch "";
            defer if (payload.len > 0) core.getAllocator().free(payload);
            if (payload.len > 0) {
                eb.emit(.group_deleted, "group", payload);
            }
        }
        return result;
    }

    fn emitMute(group_id: []const u8, user_id: []const u8, muted: bool) void {
        const eb = event_bus_mod.getEventBus();
        const payload = std.fmt.allocPrint(core.getAllocator(), "{{\"group_id\":\"{s}\",\"user_id\":\"{s}\",\"muted\":{s}}}", .{ group_id, user_id, if (muted) "true" else "false" }) catch return;
        defer core.getAllocator().free(payload);
        eb.emit(.group_member_muted, "group", payload);
    }

    pub fn getJoinedGroups(self: *GroupService, user_id: []const u8) ![]model.Group {
        return self.pers.getJoinedGroups(core.getAllocator(), user_id);
    }

    pub fn getJoinedGroupsSince(self: *GroupService, user_id: []const u8, since: i64) ![]model.Group {
        return self.pers.getJoinedGroupsSince(core.getAllocator(), user_id, since);
    }

    pub fn getMember(self: *GroupService, group_id: []const u8, user_id: []const u8) ?model.GroupMember {
        return self.pers.getMember(group_id, user_id);
    }

    pub fn isMember(self: *GroupService, group_id: []const u8, user_id: []const u8) bool {
        return self.pers.isMember(group_id, user_id);
    }

    pub fn groupCount(self: *GroupService) usize {
        return self.pers.count();
    }

    pub fn groupCountSince(self: *GroupService, start_time: i64, end_time: i64) usize {
        return self.pers.countSince(start_time, end_time);
    }

    pub fn groupCountBefore(self: *GroupService, start_time: i64) usize {
        return self.pers.countBefore(start_time);
    }

    pub fn groupCountByDay(self: *GroupService, allocator: std.mem.Allocator, start_time: i64, end_time: i64) ![]model.DayCount {
        return self.pers.countByDay(allocator, start_time, end_time);
    }

    pub fn activeGroupCount(self: *GroupService) usize {
        return self.pers.activeCount();
    }

    pub fn updateGroup(self: *GroupService, group_id: []const u8, input: model.GroupUpdateInput) !?model.Group {
        return try self.pers.update(group_id, input);
    }

    pub fn setGroupInfo(self: *GroupService, group_id: []const u8, group_name: ?[]const u8, notification: ?[]const u8, introduction: ?[]const u8, face_url: ?[]const u8) !?model.Group {
        const wh_payload = try std.fmt.allocPrint(core.getAllocator(), "{{\"groupID\":\"{s}\"}}", .{group_id});
        defer core.getAllocator().free(wh_payload);
        try webhook.callBefore("before_set_group_info", wh_payload);
        const updated = try self.pers.update(group_id, .{
            .group_name = group_name,
            .notification = notification,
            .introduction = introduction,
            .face_url = face_url,
        });
        if (updated != null) {
            const eb = event_bus_mod.getEventBus();
            if (std.fmt.allocPrint(core.getAllocator(), "{{\"group_id\":\"{s}\"}}", .{group_id})) |payload| {
                defer core.getAllocator().free(payload);
                eb.emit(.group_updated, "group", payload);
            } else |_| {}
        }
        return updated;
    }

    pub fn setGroupInfoEx(self: *GroupService, group_id: []const u8, ex: []const u8) !?model.Group {
        const wh_payload = try std.fmt.allocPrint(core.getAllocator(), "{{\"groupID\":\"{s}\"}}", .{group_id});
        defer core.getAllocator().free(wh_payload);
        try webhook.callBefore("before_set_group_info", wh_payload);
        return try self.pers.update(group_id, .{ .ex = ex });
    }

    pub fn muteGroup(self: *GroupService, group_id: []const u8) !bool {
        const result = try self.pers.muteGroup(group_id, true);
        if (result) emitGroupMute(group_id, true);
        return result;
    }

    pub fn cancelMuteGroup(self: *GroupService, group_id: []const u8) !bool {
        const result = try self.pers.muteGroup(group_id, false);
        if (result) emitGroupMute(group_id, false);
        return result;
    }

    fn emitGroupMute(group_id: []const u8, muted: bool) void {
        const eb = event_bus_mod.getEventBus();
        const payload = std.fmt.allocPrint(core.getAllocator(), "{{\"group_id\":\"{s}\",\"muted\":{s}}}", .{ group_id, if (muted) "true" else "false" }) catch return;
        defer core.getAllocator().free(payload);
        eb.emit(.group_muted, "group", payload);
    }

    pub fn muteMember(self: *GroupService, group_id: []const u8, user_id: []const u8, mute_end_time: i64) !bool {
        const result = try self.pers.muteMember(group_id, user_id, mute_end_time);
        if (result) emitMute(group_id, user_id, true);
        return result;
    }

    pub fn cancelMuteMember(self: *GroupService, group_id: []const u8, user_id: []const u8) !bool {
        const result = try self.pers.muteMember(group_id, user_id, 0);
        if (result) emitMute(group_id, user_id, false);
        return result;
    }

    pub fn setGroupMemberInfo(self: *GroupService, group_id: []const u8, user_id: []const u8, nickname: ?[]const u8, face_url: ?[]const u8, role_level: ?i16, ex: ?[]const u8) !bool {
        const wh_payload = try std.fmt.allocPrint(core.getAllocator(), "{{\"groupID\":\"{s}\",\"userID\":\"{s}\"}}", .{ group_id, user_id });
        defer core.getAllocator().free(wh_payload);
        try webhook.callBefore("before_set_group_member_info", wh_payload);

        const result = try self.pers.setMemberInfo(group_id, user_id, nickname, face_url, role_level, ex);
        if (result) {
            const eb = event_bus_mod.getEventBus();
            const payload = try std.fmt.allocPrint(core.getAllocator(), "{{\"group_id\":\"{s}\",\"user_id\":\"{s}\"}}", .{ group_id, user_id });
            defer core.getAllocator().free(payload);
            eb.emit(.group_member_info_changed, "group", payload);
        }
        return result;
    }

    pub fn deleteGroupRequest(self: *GroupService, user_id: []const u8, group_id: []const u8) !bool {
        return try self.pers.deleteGroupRequest(user_id, group_id);
    }

    pub fn joinGroup(self: *GroupService, user_id: []const u8, group_id: []const u8, req_msg: []const u8) !void {
        const wh_payload = try std.json.Stringify.valueAlloc(core.getAllocator(), .{
            .groupID = group_id,
            .userID = user_id,
            .reqMsg = req_msg,
        }, .{});
        defer core.getAllocator().free(wh_payload);
        try webhook.callBefore("before_join_group", wh_payload);

        const group = self.pers.get(group_id) orelse return error.GroupNotFound;
        switch (group.need_verification) {
            0 => {
                // No verification required: join directly (no pending request).
                try self.addMember(group_id, user_id, "");
            },
            2 => {
                // All join requests rejected.
                return error.GroupJoinRejected;
            },
            else => {
                // Requires admin approval (1, or unknown treated as approval):
                // create a pending request and tip the owner/admins (1503).
                try self.pers.addGroupRequest(user_id, group_id, req_msg);
                self.sendJoinApplicationTips(group_id, user_id, req_msg);
            },
        }
    }

    /// ContentType 1503 (GroupApplicationCreated): notify the group's
    /// owner/admins that `user_id` applied. Runs after the request row is
    /// written (no transaction is open here). No-op unless main.zig wired the
    /// message sink, so unit tests and isolated boots stay silent.
    fn sendJoinApplicationTips(self: *GroupService, group_id: []const u8, user_id: []const u8, req_msg: []const u8) void {
        if (!notify.hasSink()) return;
        const allocator = self.allocator;
        const members = self.pers.getAdminMembers(allocator, group_id) catch |e| {
            core.logJson(.{ .event = "group_application_tip_members_failed", .module = "group", .level = "warn", .err = @errorName(e) });
            return;
        };
        defer freeMembers(allocator, members);
        const recipients = selectApplicationTipRecipients(allocator, members, user_id) catch return;
        defer allocator.free(recipients);
        if (recipients.len == 0) return;
        const content = notify.joinApplicationContent(allocator, group_id, user_id, req_msg) catch return;
        defer allocator.free(content);
        notify.dispatchToRecipients(recipients, user_id, "", .join_group_application, content);
    }

    pub fn respondGroupRequest(self: *GroupService, user_id: []const u8, group_id: []const u8, handled_msg: []const u8, accept: bool, handler_user_id: []const u8) !bool {
        const handled = try self.pers.respondGroupRequest(user_id, group_id, handled_msg, accept, handler_user_id);
        if (handled) {
            // ContentType 1505 (accepted) / 1506 (rejected) to the applicant.
            // The application row is already updated; no transaction is open.
            self.sendApplicationResultTip(group_id, user_id, accept, handler_user_id);
        }
        return handled;
    }

    fn sendApplicationResultTip(self: *GroupService, group_id: []const u8, user_id: []const u8, accept: bool, handler_user_id: []const u8) void {
        if (!notify.hasSink()) return;
        const allocator = self.allocator;
        const content = notify.applicationResultContent(allocator, group_id, user_id, accept) catch return;
        defer allocator.free(content);
        notify.dispatch(
            if (handler_user_id.len > 0) handler_user_id else "system",
            user_id,
            "",
            if (accept) .group_application_accepted else .group_application_rejected,
            content,
        );
    }

    pub fn getRecvGroupApplications(self: *GroupService, user_id: []const u8) ![]model.GroupRequest {
        return try self.pers.getGroupRequests(core.getAllocator(), null, user_id, 0);
    }

    pub fn getUserReqGroupApplications(self: *GroupService, user_id: []const u8) ![]model.GroupRequest {
        return try self.pers.getGroupRequests(core.getAllocator(), null, user_id, null);
    }

    pub fn getGroupUsersReqApplicationList(self: *GroupService, group_id: []const u8) ![]model.GroupRequest {
        return try self.pers.getGroupRequests(core.getAllocator(), group_id, null, 0);
    }

    pub fn getSpecifiedUserGroupRequestInfo(self: *GroupService, user_id: []const u8, group_id: []const u8) !?model.GroupRequest {
        const list = try self.pers.getGroupRequests(core.getAllocator(), group_id, user_id, null);
        if (list.len == 0) return null;
        return list[0];
    }
};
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

const std_testing = @import("std");
fn testGroupMember(user_id: []const u8, role_level: i16) model.GroupMember {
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

test "group notify: reviewer selection and admin roles" {
    const allocator = std_testing.testing.allocator;
    const members = [_]model.GroupMember{
        testGroupMember("owner", @backingInt(model.MemberRole.owner)),
        testGroupMember("admin", @backingInt(model.MemberRole.admin)),
        testGroupMember("member", @backingInt(model.MemberRole.member)),
        testGroupMember("applicant", @backingInt(model.MemberRole.admin)),
        testGroupMember("nobody", 0),
    };
    try std_testing.testing.expect(isAdminRole(@backingInt(model.MemberRole.owner)));
    try std_testing.testing.expect(isAdminRole(@backingInt(model.MemberRole.admin)));
    try std_testing.testing.expect(!isAdminRole(@backingInt(model.MemberRole.member)));
    try std_testing.testing.expect(!isAdminRole(0));

    const recipients = try selectApplicationTipRecipients(allocator, &members, "applicant");
    defer allocator.free(recipients);
    try std_testing.testing.expectEqual(@as(usize, 2), recipients.len);
    try std_testing.testing.expectEqualStrings("owner", recipients[0]);
    try std_testing.testing.expectEqualStrings("admin", recipients[1]);
}
