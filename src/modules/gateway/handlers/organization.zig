// Domain handlers split from gateway/handlers.zig.
// Handler bodies are verbatim copies; routes live in ../handlers.zig.
// File: organization.zig
//
// Enterprise organization surface (Phase 94): organization settings,
// department tree CRUD, member mapping CRUD, membership-aware admin user
// listing and CSV/JSON import. Existing read endpoints are preserved.

const std = @import("std");
const core = @import("core");
const zmodu = @import("zmodu");
const http = zmodu.http;
const organization_mod = @import("../../organization/api.zig");
const user_mod = @import("../../user/api.zig");
const user_model = @import("../../user/model.zig");
const auth_mod = @import("../../auth/api.zig");
const dto = @import("../dto.zig");
const GatewayRoutes = @import("../handlers.zig").GatewayRoutes;
const helpers = @import("helpers.zig");
const sendOk = helpers.sendOk;
const sendFail = helpers.sendFail;

// ============================================================
// JSON DTOs (admin panel camelCase contract)
// ============================================================

const DepartmentJson = struct {
    departmentID: []const u8,
    name: []const u8,
    faceURL: []const u8,
    parentDepartmentID: []const u8,
    order: i32,
    createTime: i64,
    subDepartmentNum: i32,
    memberNum: i32,
};

const DepartmentNodeJson = struct {
    department: DepartmentJson,
    subdepartments: []const DepartmentNodeJson,
};

const OrgMemberJson = struct {
    departmentID: []const u8,
    departmentName: []const u8,
    position: []const u8,
    station: []const u8,
    order: i32,
    entryTime: ?i64,
    terminationTime: ?i64,
    createTime: i64,
};

const AdminUserJson = struct {
    userID: []const u8,
    nickname: []const u8,
    faceURL: []const u8,
    gender: i16,
    level: i16,
    birth: ?i64,
    areaCode: []const u8,
    phoneNumber: []const u8,
    email: []const u8,
    account: []const u8,
    ex: []const u8,
    appMangerLevel: i16,
    globalRecvMsgOpt: i16,
    createTime: i64,
};

const OrgUserJson = struct {
    user: AdminUserJson,
    member: OrgMemberJson,
    members: []const OrgMemberJson,
    disabled: bool,
};

fn departmentJson(d: organization_mod.Department) DepartmentJson {
    return .{
        .departmentID = d.department_id,
        .name = d.name,
        .faceURL = d.face_url,
        .parentDepartmentID = d.parent_department_id,
        .order = d.order,
        .createTime = d.create_time,
        .subDepartmentNum = d.sub_department_num,
        .memberNum = d.member_num,
    };
}

fn adminUserJson(row: organization_mod.OrgUserRow) AdminUserJson {
    return .{
        .userID = row.user_id,
        .nickname = row.nickname,
        .faceURL = row.face_url,
        .gender = row.gender,
        .level = 0,
        .birth = if (row.birth) |b| b * 1000 else null,
        .areaCode = row.area_code,
        .phoneNumber = row.telephone,
        .email = "",
        // OpenIM chat accounts are keyed by user ID in zim.
        .account = row.user_id,
        .ex = row.ex,
        .appMangerLevel = row.app_manager_level,
        .globalRecvMsgOpt = 0,
        .createTime = row.user_create_time,
    };
}

fn orgMemberJson(row: organization_mod.OrgUserRow) OrgMemberJson {
    return .{
        .departmentID = row.department_id,
        .departmentName = row.department_name,
        .position = row.position,
        .station = row.station,
        .order = row.order,
        .entryTime = row.entry_time,
        .terminationTime = row.termination_time,
        .createTime = row.member_create_time,
    };
}

fn emptyOrgMemberJson() OrgMemberJson {
    return .{
        .departmentID = "",
        .departmentName = "",
        .position = "",
        .station = "",
        .order = 0,
        .entryTime = null,
        .terminationTime = null,
        .createTime = 0,
    };
}

fn buildDepartmentTree(
    allocator: std.mem.Allocator,
    all: []const organization_mod.Department,
    parent_department_id: []const u8,
    depth: usize,
) ![]const DepartmentNodeJson {
    if (depth > 32) return &[_]DepartmentNodeJson{};
    var nodes = std.ArrayList(DepartmentNodeJson).empty;
    for (all) |d| {
        if (std.mem.eql(u8, d.parent_department_id, parent_department_id)) {
            const children = try buildDepartmentTree(allocator, all, d.department_id, depth + 1);
            try nodes.append(allocator, .{
                .department = departmentJson(d),
                .subdepartments = children,
            });
        }
    }
    return nodes.toOwnedSlice(allocator);
}

fn loadBlockedUsers(allocator: std.mem.Allocator) std.StringHashMapUnmanaged(void) {
    var blocked: std.StringHashMapUnmanaged(void) = .{};
    const ids = organization_mod.getBlockedUserIds(allocator) catch return blocked;
    for (ids) |id| blocked.put(allocator, id, {}) catch {};
    return blocked;
}

fn buildOrgUsers(
    allocator: std.mem.Allocator,
    rows: []const organization_mod.OrgUserRow,
    blocked: *const std.StringHashMapUnmanaged(void),
) ![]const OrgUserJson {
    var out = std.ArrayList(OrgUserJson).empty;
    var members = std.ArrayList(OrgMemberJson).empty;
    var current: ?OrgUserJson = null;

    for (rows) |row| {
        const same_user = if (current) |c| std.mem.eql(u8, c.user.userID, row.user_id) else false;
        if (!same_user) {
            if (current) |c| {
                var done = c;
                done.members = try members.toOwnedSlice(allocator);
                done.member = if (done.members.len > 0) done.members[0] else emptyOrgMemberJson();
                try out.append(allocator, done);
                members = .empty;
            }
            current = .{
                .user = adminUserJson(row),
                .member = emptyOrgMemberJson(),
                .members = &[_]OrgMemberJson{},
                .disabled = blocked.contains(row.user_id),
            };
        }
        if (row.department_id.len > 0) {
            try members.append(allocator, orgMemberJson(row));
        }
    }

    if (current) |c| {
        var done = c;
        done.members = try members.toOwnedSlice(allocator);
        done.member = if (done.members.len > 0) done.members[0] else emptyOrgMemberJson();
        try out.append(allocator, done);
    }
    return out.toOwnedSlice(allocator);
}

fn isHexString(s: []const u8) bool {
    if (s.len != 32) return false;
    for (s) |ch| {
        const ok = (ch >= '0' and ch <= '9') or (ch >= 'a' and ch <= 'f') or (ch >= 'A' and ch <= 'F');
        if (!ok) return false;
    }
    return true;
}

// ============================================================
// Existing read endpoints (preserved)
// ============================================================

pub fn handleGetDepartments(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const GetReq = struct {
        departmentIDs: ?[][]const u8 = null,
    };
    const req = ctx.bindJson(GetReq) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    const depts = organization_mod.getDepartments(core.getAllocator(), req.departmentIDs) catch |err| {
        return sendFail(ctx, core.ErrorCode.get_departments, @errorName(err));
    };
    var depts_json = std.ArrayList(@TypeOf(dto.departmentToJson(depts[0]))).empty;
    defer depts_json.deinit(core.getAllocator());
    for (depts) |d| {
        try depts_json.append(core.getAllocator(), dto.departmentToJson(d));
    }
    return sendOk(ctx, .{ .departments = depts_json.items });
}

pub fn handleGetOrganization(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const org = organization_mod.getOrganization() catch |err| {
        return sendFail(ctx, core.ErrorCode.get_organization, @errorName(err));
    };
    if (org == null) return sendFail(ctx, 404, "Not Found");
    return sendOk(ctx, dto.organizationToJson(org.?));
}

pub fn handleGetSubDepartmentsAndMembers(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const GetReq = struct {
        departmentID: ?[]const u8 = null,
    };
    const req = ctx.bindJson(GetReq) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    const result = organization_mod.getSubDepartmentsAndMembers(core.getAllocator(), req.departmentID) catch |err| {
        return sendFail(ctx, core.ErrorCode.get_sub_departments_and_members, @errorName(err));
    };
    var members_json = std.ArrayList(@TypeOf(dto.orgMemberToJson(result.members[0]))).empty;
    defer members_json.deinit(core.getAllocator());
    for (result.members) |m| {
        try members_json.append(core.getAllocator(), dto.orgMemberToJson(m));
    }
    var sub_depts_json = std.ArrayList(@TypeOf(dto.departmentToJson(result.sub_departments[0]))).empty;
    defer sub_depts_json.deinit(core.getAllocator());
    for (result.sub_departments) |d| {
        try sub_depts_json.append(core.getAllocator(), dto.departmentToJson(d));
    }
    var parents_json = std.ArrayList(@TypeOf(dto.departmentToJson(result.parents[0]))).empty;
    defer parents_json.deinit(core.getAllocator());
    for (result.parents) |d| {
        try parents_json.append(core.getAllocator(), dto.departmentToJson(d));
    }
    return sendOk(ctx, .{
        .department = dto.departmentToJson(result.department),
        .members = members_json.items,
        .subDepartments = sub_depts_json.items,
        .parents = parents_json.items,
    });
}

pub fn handleGetUsersInDepartments(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const GetReq = struct {
        userIDs: [][]const u8,
    };
    const req = ctx.bindJson(GetReq) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    const members = organization_mod.getUsersInDepartments(core.getAllocator(), req.userIDs) catch |err| {
        return sendFail(ctx, core.ErrorCode.get_users_in_departments, @errorName(err));
    };
    var members_json = std.ArrayList(@TypeOf(dto.orgMemberToJson(members[0]))).empty;
    defer members_json.deinit(core.getAllocator());
    for (members) |m| {
        try members_json.append(core.getAllocator(), dto.orgMemberToJson(m));
    }
    return sendOk(ctx, .{ .members = members_json.items });
}

pub fn handleSearchOrganizationUsers(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const SearchReq = struct {
        keyword: []const u8,
        pageNumber: u32 = 1,
        showNumber: u32 = 20,
    };
    const req = ctx.bindJson(SearchReq) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    const users = organization_mod.searchOrganizationUsers(core.getAllocator(), req.keyword, req.pageNumber, req.showNumber) catch |err| {
        return sendFail(ctx, core.ErrorCode.search_organization_users, @errorName(err));
    };
    var users_json = std.ArrayList(@TypeOf(dto.orgMemberToJson(users[0]))).empty;
    defer users_json.deinit(core.getAllocator());
    for (users) |u| {
        try users_json.append(core.getAllocator(), dto.orgMemberToJson(u));
    }
    return sendOk(ctx, .{ .users = users_json.items });
}

// ============================================================
// Organization settings
// ============================================================

pub fn handleGetOrganizationInfo(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const org = organization_mod.getOrganization() catch |err| {
        return sendFail(ctx, core.ErrorCode.get_organization, @errorName(err));
    };
    if (org) |o| return sendOk(ctx, dto.organizationToJson(o));
    return sendOk(ctx, dto.organizationToJson(.{
        .id = "",
        .logo_url = "",
        .name = "",
        .homepage = "",
        .introduction = "",
        .create_time = 0,
    }));
}

pub fn handleSetOrganization(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const SetReq = struct {
        logoURL: ?[]const u8 = null,
        name: ?[]const u8 = null,
        homepage: ?[]const u8 = null,
        introduction: ?[]const u8 = null,
    };
    const req = ctx.bindJson(SetReq) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };

    const current = organization_mod.getOrganization() catch null;
    const current_org = current orelse organization_mod.Organization{
        .id = "",
        .logo_url = "",
        .name = "",
        .homepage = "",
        .introduction = "",
        .create_time = 0,
    };
    organization_mod.setOrganization(.{
        .logo_url = req.logoURL orelse current_org.logo_url,
        .name = req.name orelse current_org.name,
        .homepage = req.homepage orelse current_org.homepage,
        .introduction = req.introduction orelse current_org.introduction,
    }) catch |err| {
        return sendFail(ctx, core.ErrorCode.set_organization, @errorName(err));
    };
    return sendOk(ctx, null);
}

// ============================================================
// Department CRUD
// ============================================================

pub fn handleGetAllDepartments(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const all = organization_mod.getAllDepartments(core.getAllocator()) catch |err| {
        return sendFail(ctx, core.ErrorCode.get_all_departments, @errorName(err));
    };
    const roots = buildDepartmentTree(core.getAllocator(), all, "", 0) catch |err| {
        return sendFail(ctx, core.ErrorCode.get_all_departments, @errorName(err));
    };
    return sendOk(ctx, .{ .departments = roots });
}

pub fn handleAddDepartment(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const AddReq = struct {
        departmentID: ?[]const u8 = null,
        name: []const u8,
        faceURL: ?[]const u8 = null,
        parentDepartmentID: ?[]const u8 = null,
        order: ?i32 = null,
    };
    const req = ctx.bindJson(AddReq) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    const department_id = organization_mod.createDepartment(.{
        .department_id = req.departmentID,
        .name = req.name,
        .face_url = req.faceURL orelse "",
        .parent_department_id = req.parentDepartmentID orelse "",
        .order = req.order,
    }) catch |err| {
        return sendFail(ctx, core.ErrorCode.add_department, @errorName(err));
    };
    return sendOk(ctx, .{ .departmentID = department_id });
}

pub fn handleUpdateDepartment(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const UpdateReq = struct {
        departmentID: []const u8,
        name: ?[]const u8 = null,
        faceURL: ?[]const u8 = null,
        parentDepartmentID: ?[]const u8 = null,
        order: ?i32 = null,
    };
    const req = ctx.bindJson(UpdateReq) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    const updated = organization_mod.updateDepartment(.{
        .department_id = req.departmentID,
        .name = req.name,
        .face_url = req.faceURL,
        .parent_department_id = req.parentDepartmentID,
        .order = req.order,
    }) catch |err| {
        return sendFail(ctx, core.ErrorCode.update_department, @errorName(err));
    };
    if (!updated) return sendFail(ctx, core.ErrorCode.update_department, "DepartmentNotFound");
    return sendOk(ctx, null);
}

pub fn handleDeleteDepartment(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const DeleteReq = struct {
        departmentIDs: ?[][]const u8 = null,
        departmentID: ?[]const u8 = null,
    };
    const req = ctx.bindJson(DeleteReq) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    const ids: []const []const u8 = if (req.departmentIDs) |department_ids|
        department_ids
    else if (req.departmentID) |id|
        &[_][]const u8{id}
    else
        return sendFail(ctx, 400, "departmentIDs required");

    const deleted = organization_mod.deleteDepartments(ids) catch |err| {
        return sendFail(ctx, core.ErrorCode.delete_department, @errorName(err));
    };
    return sendOk(ctx, .{ .deleted = deleted });
}

pub fn handleSortDepartment(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const SortReq = struct {
        departmentID: []const u8,
        nextDepartmentID: ?[]const u8 = null,
    };
    const req = ctx.bindJson(SortReq) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    organization_mod.sortDepartment(req.departmentID, req.nextDepartmentID orelse "") catch |err| {
        return sendFail(ctx, core.ErrorCode.sort_department, @errorName(err));
    };
    return sendOk(ctx, null);
}

// ============================================================
// Department expand (sub-departments + membership-aware users)
// ============================================================

pub fn handleExpandDepartment(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const ExpandReq = struct {
        departmentID: ?[]const u8 = null,
    };
    const req = ctx.bindJson(ExpandReq) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    const department_id = req.departmentID orelse "";
    const allocator = core.getAllocator();

    var department: organization_mod.Department = undefined;
    if (department_id.len > 0) {
        department = (organization_mod.getDepartment(allocator, department_id) catch |err| {
            return sendFail(ctx, core.ErrorCode.get_sub_departments_and_members, @errorName(err));
        }) orelse return sendFail(ctx, 404, "DepartmentNotFound");
    } else {
        department = (organization_mod.getDepartment(allocator, "dept_root") catch null) orelse .{
            .department_id = "",
            .name = "",
            .face_url = "",
            .parent_department_id = "",
            .order = 0,
            .create_time = 0,
            .sub_department_num = 0,
            .member_num = 0,
        };
    }

    const rows = organization_mod.getOrganizationUsers(allocator, department_id, null) catch |err| {
        return sendFail(ctx, core.ErrorCode.get_department_users, @errorName(err));
    };
    var blocked = loadBlockedUsers(allocator);
    defer blocked.deinit(allocator);
    const users = buildOrgUsers(allocator, rows, &blocked) catch |err| {
        return sendFail(ctx, core.ErrorCode.get_department_users, @errorName(err));
    };

    const sub_departments = organization_mod.getSubDepartments(allocator, department_id) catch &[_]organization_mod.Department{};
    var sub_json = std.ArrayList(DepartmentJson).empty;
    for (sub_departments) |d| {
        try sub_json.append(allocator, departmentJson(d));
    }

    const all = organization_mod.getAllDepartments(allocator) catch &[_]organization_mod.Department{};
    const sub_tree = buildDepartmentTree(allocator, all, department_id, 0) catch &[_]DepartmentNodeJson{};

    var parents_json = std.ArrayList(DepartmentJson).empty;
    var cursor = department.parent_department_id;
    var depth: usize = 0;
    while (cursor.len > 0 and depth < 32) : (depth += 1) {
        const parent = (organization_mod.getDepartment(allocator, cursor) catch null) orelse break;
        try parents_json.append(allocator, departmentJson(parent));
        cursor = parent.parent_department_id;
    }

    return sendOk(ctx, .{
        .department = departmentJson(department),
        .members = users,
        .departments = sub_json.items,
        .subDepartments = sub_tree,
        .parents = parents_json.items,
    });
}

// ============================================================
// Department members
// ============================================================

pub fn handleAddDepartmentMember(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const AddReq = struct {
        departmentID: []const u8,
        userID: ?[]const u8 = null,
        userIDs: ?[][]const u8 = null,
        position: ?[]const u8 = null,
        station: ?[]const u8 = null,
        order: ?i32 = null,
        entryTime: ?i64 = null,
        terminationTime: ?i64 = null,
    };
    const req = ctx.bindJson(AddReq) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };

    var added: usize = 0;
    if (req.userIDs) |ids| {
        for (ids) |user_id| {
            try addOneMember(ctx, user_id, req);
            added += 1;
        }
    } else if (req.userID) |user_id| {
        try addOneMember(ctx, user_id, req);
        added = 1;
    } else {
        return sendFail(ctx, 400, "userID required");
    }
    return sendOk(ctx, .{ .added = added });
}

fn addOneMember(ctx: *http.Context, user_id: []const u8, req: anytype) !void {
    if ((user_mod.getUser(user_id) catch null) == null) {
        try sendFail(ctx, 404, "UserNotFound");
        return error.UserNotFound;
    }
    organization_mod.addDepartmentMember(.{
        .user_id = user_id,
        .department_id = req.departmentID,
        .position = req.position orelse "",
        .station = req.station orelse "",
        .order = req.order,
        .entry_time = req.entryTime,
        .termination_time = req.terminationTime,
    }) catch |err| {
        try sendFail(ctx, core.ErrorCode.add_department_member, @errorName(err));
        return error.AddMemberFailed;
    };
}

pub fn handleDeleteDepartmentMember(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const DelReq = struct {
        userID: ?[]const u8 = null,
        departmentID: ?[]const u8 = null,
        list: ?[]const struct {
            userID: []const u8,
            departmentID: []const u8,
        } = null,
    };
    const req = ctx.bindJson(DelReq) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };

    var removed: usize = 0;
    if (req.list) |list| {
        for (list) |item| {
            removed += organization_mod.removeDepartmentMember(item.userID, item.departmentID) catch |err| {
                return sendFail(ctx, core.ErrorCode.delete_department_member, @errorName(err));
            };
        }
    } else {
        const user_id = req.userID orelse return sendFail(ctx, 400, "userID required");
        if (req.departmentID) |department_id| {
            if (department_id.len > 0) {
                removed = organization_mod.removeDepartmentMember(user_id, department_id) catch |err| {
                    return sendFail(ctx, core.ErrorCode.delete_department_member, @errorName(err));
                };
                return sendOk(ctx, .{ .removed = removed });
            }
        }
        // No department selected: detach the user from every department.
        const allocator = core.getAllocator();
        const rows = organization_mod.getOrganizationUsers(allocator, null, &.{user_id}) catch |err| {
            return sendFail(ctx, core.ErrorCode.delete_department_member, @errorName(err));
        };
        for (rows) |row| {
            if (row.department_id.len == 0) continue;
            removed += organization_mod.removeDepartmentMember(user_id, row.department_id) catch |err| {
                return sendFail(ctx, core.ErrorCode.delete_department_member, @errorName(err));
            };
        }
    }
    return sendOk(ctx, .{ .removed = removed });
}

pub fn handleUpdateDepartmentMember(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const UpdateReq = struct {
        userID: []const u8,
        departmentID: []const u8,
        position: ?[]const u8 = null,
        station: ?[]const u8 = null,
        order: ?i32 = null,
        entryTime: ?i64 = null,
        terminationTime: ?i64 = null,
    };
    const req = ctx.bindJson(UpdateReq) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    if ((user_mod.getUser(req.userID) catch null) == null) return sendFail(ctx, 404, "UserNotFound");
    organization_mod.updateDepartmentMember(.{
        .user_id = req.userID,
        .department_id = req.departmentID,
        .position = req.position,
        .station = req.station,
        .order = req.order,
        .entry_time = req.entryTime,
        .termination_time = req.terminationTime,
    }) catch |err| {
        return sendFail(ctx, core.ErrorCode.update_department_member, @errorName(err));
    };
    return sendOk(ctx, null);
}

pub fn handleMoveDepartmentMember(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const Move = struct {
        userID: []const u8,
        departmentID: []const u8,
        currentDepartmentID: ?[]const u8 = null,
        position: ?[]const u8 = null,
        station: ?[]const u8 = null,
    };
    const MoveReq = struct {
        moves: []const Move,
    };
    const req = ctx.bindJson(MoveReq) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    for (req.moves) |move| {
        if ((user_mod.getUser(move.userID) catch null) == null) return sendFail(ctx, 404, "UserNotFound");
        organization_mod.moveDepartmentMember(.{
            .user_id = move.userID,
            .department_id = move.departmentID,
            .current_department_id = move.currentDepartmentID,
            .position = move.position,
            .station = move.station,
        }) catch |err| {
            return sendFail(ctx, core.ErrorCode.move_department_member, @errorName(err));
        };
    }
    return sendOk(ctx, .{ .moved = req.moves.len });
}

// ============================================================
// Admin user listing / creation / update
// ============================================================

pub fn handleGetDepartmentUsers(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const GetReq = struct {
        userIDs: ?[][]const u8 = null,
        departmentID: ?[]const u8 = null,
    };
    const req = ctx.bindJson(GetReq) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    const allocator = core.getAllocator();
    const rows = organization_mod.getOrganizationUsers(allocator, req.departmentID, req.userIDs) catch |err| {
        return sendFail(ctx, core.ErrorCode.get_department_users, @errorName(err));
    };
    var blocked = loadBlockedUsers(allocator);
    defer blocked.deinit(allocator);
    const users = buildOrgUsers(allocator, rows, &blocked) catch |err| {
        return sendFail(ctx, core.ErrorCode.get_department_users, @errorName(err));
    };
    return sendOk(ctx, .{ .users = users });
}

pub fn handleAddOrganizationUser(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const NewUser = struct {
        userID: ?[]const u8 = null,
        nickname: []const u8,
        faceURL: ?[]const u8 = null,
        birth: ?i64 = null,
        gender: i16 = 1,
        email: ?[]const u8 = null,
        areaCode: ?[]const u8 = null,
        phoneNumber: ?[]const u8 = null,
        account: ?[]const u8 = null,
        password: []const u8,
    };
    const Assignment = struct {
        departmentID: []const u8,
        position: ?[]const u8 = null,
        station: ?[]const u8 = null,
        order: ?i32 = null,
        entryTime: ?i64 = null,
        terminationTime: ?i64 = null,
    };
    const AddUserReq = struct {
        user: NewUser,
        departments: ?[]const Assignment = null,
    };
    const req = ctx.bindJson(AddUserReq) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    if (req.user.nickname.len == 0) return sendFail(ctx, 400, "nickname required");
    if (req.user.password.len == 0) return sendFail(ctx, 400, "password required");

    const allocated_id = req.user.account orelse req.user.userID;
    const user_id: []const u8 = if (allocated_id) |id|
        id
    else
        user_model.generateUserID(core.getAllocator()) catch |err| {
            return sendFail(ctx, core.ErrorCode.add_organization_user, @errorName(err));
        };

    // Validate assignments before creating the account (avoids orphan users).
    if (req.departments) |assignments| {
        for (assignments) |a| {
            const dept = organization_mod.getDepartment(core.getAllocator(), a.departmentID) catch null;
            if (dept == null) return sendFail(ctx, 404, "DepartmentNotFound");
        }
    }

    const user = user_mod.createUser(.{
        .user_id = user_id,
        .nickname = req.user.nickname,
        .face_url = req.user.faceURL,
        .gender = req.user.gender,
        .area_code = req.user.areaCode orelse "",
        .telephone = req.user.phoneNumber orelse "",
        .password = req.user.password,
    }) catch |err| {
        return sendFail(ctx, core.ErrorCode.add_organization_user, @errorName(err));
    };
    errdefer _ = user_mod.deleteUser(user.user_id);

    // The admin panel sends MD5(password). Login accepts 32-char MD5 hashes,
    // so store it verbatim instead of double-hashing inside PBKDF2.
    if (isHexString(req.user.password)) {
        _ = user_mod.updatePassword(user.user_id, req.user.password);
    }
    if (req.user.birth) |birth| {
        if (birth > 0) organization_mod.updateUserBirth(user.user_id, birth) catch |err| {
            core.logJson(.{ .event = "org_import_birth_failed", .user = user.user_id, .level = "warn", .err = @errorName(err) });
        };
    }

    if (req.departments) |assignments| {
        for (assignments) |a| {
            organization_mod.addDepartmentMember(.{
                .user_id = user.user_id,
                .department_id = a.departmentID,
                .position = a.position orelse "",
                .station = a.station orelse "",
                .order = a.order,
                .entry_time = a.entryTime,
                .termination_time = a.terminationTime,
            }) catch |err| {
                // Roll back the account and any memberships already created
                // (department_members has no user FK, so deleting the user is
                // not enough to clean them up).
                for (assignments) |cleanup| {
                    _ = organization_mod.removeDepartmentMember(user.user_id, cleanup.departmentID) catch {};
                }
                _ = user_mod.deleteUser(user.user_id);
                return sendFail(ctx, core.ErrorCode.add_organization_user, @errorName(err));
            };
        }
    }
    return sendOk(ctx, .{ .userID = user.user_id });
}

pub fn handleUpdateOrganizationUser(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const UpdateReq = struct {
        userID: []const u8,
        nickname: ?[]const u8 = null,
        faceURL: ?[]const u8 = null,
        gender: ?i16 = null,
        birth: ?i64 = null,
        areaCode: ?[]const u8 = null,
        phoneNumber: ?[]const u8 = null,
        telephone: ?[]const u8 = null,
        email: ?[]const u8 = null,
        password: ?[]const u8 = null,
        departmentID: ?[]const u8 = null,
        position: ?[]const u8 = null,
        station: ?[]const u8 = null,
    };
    const req = ctx.bindJson(UpdateReq) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    if ((user_mod.getUser(req.userID) catch null) == null) return sendFail(ctx, 404, "UserNotFound");

    _ = user_mod.updateUser(req.userID, .{
        .nickname = req.nickname,
        .face_url = req.faceURL,
        .gender = req.gender,
        .area_code = req.areaCode,
        .telephone = req.phoneNumber orelse req.telephone,
    }) catch |err| {
        return sendFail(ctx, core.ErrorCode.update_organization_user, @errorName(err));
    };
    if (req.birth) |birth| {
        organization_mod.updateUserBirth(req.userID, birth) catch |err| {
            return sendFail(ctx, core.ErrorCode.update_organization_user, @errorName(err));
        };
    }
    if (req.password) |password| {
        if (password.len > 0) {
            if (isHexString(password)) {
                _ = user_mod.updatePassword(req.userID, password);
            } else {
                _ = auth_mod.resetPassword(req.userID, password) catch |err| {
                    return sendFail(ctx, core.ErrorCode.update_organization_user, @errorName(err));
                };
            }
        }
    }
    if (req.departmentID) |department_id| {
        organization_mod.updateDepartmentMember(.{
            .user_id = req.userID,
            .department_id = department_id,
            .position = req.position,
            .station = req.station,
        }) catch |err| {
            return sendFail(ctx, core.ErrorCode.update_department_member, @errorName(err));
        };
    }
    return sendOk(ctx, null);
}

// ============================================================
// Import (CSV upload or JSON payload) + template download
// ============================================================

pub fn handleDeleteOrganizationUser(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    // Go contract (organization.proto DeleteOrganizationUser): request
    // {userID, operationID, opUserID}, response carries only the envelope.
    // Cascade mirrors the Go model: remove every department membership
    // first, then the organization user row — in zim's merged schema the
    // account row created by /organization/user/add is that row, so it is
    // deleted through the user module's cascade delete. Idempotent:
    // deleting an unknown user is still errCode 0 (GORM Delete semantics).
    const DelReq = struct {
        userID: []const u8,
    };
    const req = ctx.bindJson(DelReq) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    _ = organization_mod.removeUserFromAllDepartments(req.userID) catch |err| {
        return sendFail(ctx, core.ErrorCode.delete_organization_user, @errorName(err));
    };
    _ = user_mod.deleteUser(req.userID);
    return sendOk(ctx, null);
}

const import_template =
    "department,parentDepartment,userID,nickname,account,password,position\n" ++
    "Engineering,,,Alice,alice,123456,Engineer\n" ++
    "Platform,Engineering,Bob,Bob,bob,123456,Backend Engineer\n";

pub fn handleImportTemplate(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    ctx.status_code = 200;
    try ctx.setHeader("Content-Type", "text/csv; charset=utf-8");
    try ctx.setHeader("Content-Disposition", "attachment; filename=\"organization_import_template.csv\"");
    try ctx.response_body.appendSlice(ctx.allocator, import_template);
    ctx.responded = true;
}

pub fn handleImportOrganization(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const ctype = ctx.header("content-type") orelse "";
    const allocator = core.getAllocator();

    var report = ImportReport{};
    if (std.mem.indexOf(u8, ctype, "multipart/form-data") != null) {
        var form = ctx.multipart(.{}) catch |err| {
            return sendFail(ctx, core.ErrorCode.import_organization, @errorName(err));
        };
        defer form.deinit();

        const part = form.file("data") orelse blk: {
            for (form.parts.items) |*p| {
                if (p.filename != null) break :blk p;
            }
            return sendFail(ctx, 400, "file part 'data' required");
        };
        // Content policy: CSV text only (extension + sniffed format agree).
        zmodu.http.UploadGuard.checkForm(&form, .{
            .extensions = &.{"csv"},
            .formats = &.{.plain},
            .max_bytes = 16 * 1024 * 1024,
        }) catch |err| {
            if (part.data.len >= 2 and part.data[0] == 'P' and part.data[1] == 'K') {
                return sendFail(ctx, core.ErrorCode.import_organization, "xlsx import is not supported; upload CSV");
            }
            return sendFail(ctx, core.ErrorCode.import_organization, @errorName(err));
        };
        report = importCsv(allocator, part.data) catch |err| {
            return sendFail(ctx, core.ErrorCode.import_organization, @errorName(err));
        };
    } else if (ctx.body) |body| {
        const trimmed = std.mem.trim(u8, body, " \t\r\n");
        if (trimmed.len > 0 and trimmed[0] == '{') {
            report = importJson(allocator, trimmed) catch |err| {
                return sendFail(ctx, core.ErrorCode.import_organization, @errorName(err));
            };
        } else {
            report = importCsv(allocator, body) catch |err| {
                return sendFail(ctx, core.ErrorCode.import_organization, @errorName(err));
            };
        }
    } else {
        return sendFail(ctx, 400, "empty import body");
    }

    return sendOk(ctx, .{
        .departments = report.departments,
        .users = report.users,
        .members = report.members,
        .skipped = report.skipped,
    });
}

const ImportReport = struct {
    departments: usize = 0,
    users: usize = 0,
    members: usize = 0,
    skipped: usize = 0,
};

fn trimField(s: []const u8) []const u8 {
    return std.mem.trim(u8, s, " \t\r\"");
}

fn findDepartmentIn(
    all: []const organization_mod.Department,
    name: []const u8,
    parent_department_id: []const u8,
) ?organization_mod.Department {
    for (all) |d| {
        if (std.mem.eql(u8, d.name, name) and std.mem.eql(u8, d.parent_department_id, parent_department_id)) {
            return d;
        }
    }
    return null;
}

fn findDepartmentByNameIn(all: []const organization_mod.Department, name: []const u8) ?organization_mod.Department {
    for (all) |d| {
        if (std.mem.eql(u8, d.name, name)) return d;
    }
    return null;
}

const CsvColumns = struct {
    department: []const u8,
    parent_department: []const u8,
    user_id: []const u8,
    nickname: []const u8,
    account: []const u8,
    password: []const u8,
    position: []const u8,
};

fn splitCsvLine(allocator: std.mem.Allocator, line: []const u8) ![]const []const u8 {
    var fields = std.ArrayList([]const u8).empty;
    var start: usize = 0;
    var i: usize = 0;
    while (i <= line.len) : (i += 1) {
        if (i == line.len or line[i] == ',') {
            try fields.append(allocator, line[start..i]);
            start = i + 1;
        }
    }
    return fields.toOwnedSlice(allocator);
}

fn csvColumns(fields: []const []const u8) CsvColumns {
    const at = struct {
        fn get(f: []const []const u8, i: usize) []const u8 {
            return if (i < f.len) trimField(f[i]) else "";
        }
    }.get;
    return .{
        .department = at(fields, 0),
        .parent_department = at(fields, 1),
        .user_id = at(fields, 2),
        .nickname = at(fields, 3),
        .account = at(fields, 4),
        .password = at(fields, 5),
        .position = at(fields, 6),
    };
}

fn importCsv(allocator: std.mem.Allocator, data: []const u8) !ImportReport {
    var report = ImportReport{};
    var all = std.ArrayList(organization_mod.Department).empty;
    const initial = try organization_mod.getAllDepartments(allocator);
    for (initial) |d| try all.append(allocator, d);

    var lines = std.mem.splitScalar(u8, data, '\n');
    var first = true;
    while (lines.next()) |raw_line| {
        const line = std.mem.trim(u8, raw_line, " \t\r");
        if (line.len == 0) continue;
        const fields = try splitCsvLine(allocator, line);
        const cols = csvColumns(fields);
        if (first) {
            first = false;
            if (std.ascii.eqlIgnoreCase(cols.department, "department")) continue;
        }
        if (cols.department.len == 0) {
            report.skipped += 1;
            continue;
        }

        const parent_id: ?[]const u8 = if (cols.parent_department.len == 0)
            ""
        else blk: {
            const parent = findDepartmentByNameIn(all.items, cols.parent_department) orelse {
                report.skipped += 1;
                break :blk null;
            };
            break :blk parent.department_id;
        };
        if (parent_id == null) continue;

        var dept = findDepartmentIn(all.items, cols.department, parent_id.?);
        if (dept == null) {
            const id = organization_mod.createDepartment(.{
                .name = cols.department,
                .parent_department_id = parent_id.?,
            }) catch {
                report.skipped += 1;
                continue;
            };
            report.departments += 1;
            const created = (try organization_mod.getDepartment(allocator, id)) orelse continue;
            try all.append(allocator, created);
            dept = created;
        }

        const requested_id = if (cols.user_id.len > 0) cols.user_id else cols.account;
        if (requested_id.len == 0) {
            report.skipped += 1;
            continue;
        }

        if ((user_mod.getUser(requested_id) catch null) == null) {
            const password = if (cols.password.len > 0) cols.password else "123456";
            const nickname = if (cols.nickname.len > 0) cols.nickname else requested_id;
            const created = user_mod.createUser(.{
                .user_id = requested_id,
                .nickname = nickname,
                .password = password,
            }) catch {
                report.skipped += 1;
                continue;
            };
            if (isHexString(password)) _ = user_mod.updatePassword(created.user_id, password);
            report.users += 1;
        }

        const added = addMembership(requested_id, dept.?.department_id, cols.position) catch {
            report.skipped += 1;
            continue;
        };
        if (added) report.members += 1;
    }
    return report;
}

fn addMembership(user_id: []const u8, department_id: []const u8, position: []const u8) !bool {
    const before = try organization_mod.getDepartmentMembers(core.getAllocator(), department_id);
    for (before) |m| {
        if (std.mem.eql(u8, m.user_id, user_id)) return false;
    }
    try organization_mod.addDepartmentMember(.{
        .user_id = user_id,
        .department_id = department_id,
        .position = position,
    });
    return true;
}

fn importJson(allocator: std.mem.Allocator, body: []const u8) !ImportReport {
    const DepartmentIn = struct {
        departmentID: ?[]const u8 = null,
        name: []const u8,
        parentDepartmentID: ?[]const u8 = null,
        faceURL: ?[]const u8 = null,
    };
    const UserIn = struct {
        userID: ?[]const u8 = null,
        nickname: []const u8,
        account: ?[]const u8 = null,
        password: ?[]const u8 = null,
        faceURL: ?[]const u8 = null,
        gender: i16 = 1,
        areaCode: ?[]const u8 = null,
        phoneNumber: ?[]const u8 = null,
        departmentID: ?[]const u8 = null,
        position: ?[]const u8 = null,
    };
    const ImportReq = struct {
        departments: ?[]const DepartmentIn = null,
        users: ?[]const UserIn = null,
    };
    var parsed = std.json.parseFromSlice(ImportReq, allocator, body, .{ .ignore_unknown_fields = true }) catch return error.InvalidJson;
    defer parsed.deinit();
    const req = parsed.value;

    var report = ImportReport{};
    if (req.departments) |departments| {
        for (departments) |d| {
            if (d.name.len == 0) {
                report.skipped += 1;
                continue;
            }
            const parent = d.parentDepartmentID orelse "";
            const existing = organization_mod.getDepartment(allocator, if (d.departmentID) |id| id else "") catch null;
            if (existing != null) continue;
            _ = organization_mod.createDepartment(.{
                .department_id = d.departmentID,
                .name = d.name,
                .face_url = d.faceURL orelse "",
                .parent_department_id = parent,
            }) catch {
                report.skipped += 1;
                continue;
            };
            report.departments += 1;
        }
    }
    if (req.users) |users| {
        for (users) |u| {
            const requested_id = u.account orelse u.userID;
            if (requested_id == null or requested_id.?.len == 0) {
                report.skipped += 1;
                continue;
            }
            const user_id = requested_id.?;
            if ((user_mod.getUser(user_id) catch null) == null) {
                const password = u.password orelse "123456";
                const created = user_mod.createUser(.{
                    .user_id = user_id,
                    .nickname = u.nickname,
                    .face_url = u.faceURL,
                    .gender = u.gender,
                    .area_code = u.areaCode orelse "",
                    .telephone = u.phoneNumber orelse "",
                    .password = password,
                }) catch {
                    report.skipped += 1;
                    continue;
                };
                if (isHexString(password)) _ = user_mod.updatePassword(created.user_id, password);
                report.users += 1;
            }
            if (u.departmentID) |department_id| {
                if (department_id.len > 0) {
                    const added = addMembership(user_id, department_id, u.position orelse "") catch {
                        report.skipped += 1;
                        continue;
                    };
                    if (added) report.members += 1;
                }
            }
        }
    }
    return report;
}
