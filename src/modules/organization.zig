const std = @import("std");
const root = @import("organization/root.zig");
const model = @import("organization/model.zig");
const persistence = @import("organization/persistence.zig");
const service = @import("organization/service.zig");

// Backward-compatible re-exports
pub const Organization = model.Organization;
pub const Department = model.Department;
pub const DepartmentMember = model.DepartmentMember;
pub const DeptMemberAndSubDept = model.DeptMemberAndSubDept;
pub const OrgUserRow = model.OrgUserRow;
pub const OrganizationUpdateInput = model.OrganizationUpdateInput;
pub const DepartmentCreateInput = model.DepartmentCreateInput;
pub const DepartmentUpdateInput = model.DepartmentUpdateInput;
pub const DepartmentMemberInput = model.DepartmentMemberInput;
pub const DepartmentMemberUpdateInput = model.DepartmentMemberUpdateInput;
pub const MoveMemberInput = model.MoveMemberInput;
pub const OrganizationStorage = persistence.OrganizationPersistence;

pub const info = root.info;

var g_service: ?service.OrganizationService = null;

pub fn init() !void {
    try root.init();
    g_service = root.getService().*;
}

pub fn deinit() void {
    root.deinit();
    g_service = null;
}

pub fn getStorage() *OrganizationStorage {
    return &g_service.?.pers;
}

// Public API functions (backward compatible)
pub fn getOrganization() !?Organization {
    return root.getService().getOrganization();
}

pub fn setOrganization(input: OrganizationUpdateInput) !void {
    return root.getService().setOrganization(input);
}

pub fn getDepartments(allocator: std.mem.Allocator, department_ids: ?[]const []const u8) ![]Department {
    return root.getService().getDepartments(allocator, department_ids);
}

pub fn getAllDepartments(allocator: std.mem.Allocator) ![]Department {
    return root.getService().getAllDepartments(allocator);
}

pub fn getDepartment(allocator: std.mem.Allocator, department_id: []const u8) !?Department {
    return root.getService().getDepartment(allocator, department_id);
}

pub fn getSubDepartments(allocator: std.mem.Allocator, parent_department_id: []const u8) ![]Department {
    return root.getService().getSubDepartments(allocator, parent_department_id);
}

pub fn createDepartment(input: DepartmentCreateInput) ![]const u8 {
    return root.getService().createDepartment(input);
}

pub fn updateDepartment(input: DepartmentUpdateInput) !bool {
    return root.getService().updateDepartment(input);
}

pub fn deleteDepartments(department_ids: []const []const u8) !usize {
    return root.getService().deleteDepartments(department_ids);
}

pub fn sortDepartment(department_id: []const u8, next_department_id: []const u8) !void {
    return root.getService().sortDepartment(department_id, next_department_id);
}

pub fn getDepartmentMembers(allocator: std.mem.Allocator, department_id: []const u8) ![]DepartmentMember {
    return root.getService().getDepartmentMembers(allocator, department_id);
}

pub fn addDepartmentMember(input: DepartmentMemberInput) !void {
    return root.getService().addDepartmentMember(input);
}

pub fn updateDepartmentMember(input: DepartmentMemberUpdateInput) !void {
    return root.getService().updateDepartmentMember(input);
}

pub fn removeDepartmentMember(user_id: []const u8, department_id: []const u8) !usize {
    return root.getService().removeDepartmentMember(user_id, department_id);
}

pub fn removeUserFromAllDepartments(user_id: []const u8) !usize {
    return root.getService().removeUserFromAllDepartments(user_id);
}

pub fn moveDepartmentMember(input: MoveMemberInput) !void {
    return root.getService().moveDepartmentMember(input);
}

pub fn getUsersInDepartments(allocator: std.mem.Allocator, user_ids: []const []const u8) ![]DepartmentMember {
    return root.getService().getUsersInDepartments(allocator, user_ids);
}

pub fn getOrganizationUsers(
    allocator: std.mem.Allocator,
    department_id: ?[]const u8,
    user_ids: ?[]const []const u8,
) ![]OrgUserRow {
    return root.getService().getOrganizationUsers(allocator, department_id, user_ids);
}

pub fn getSubDepartmentsAndMembers(allocator: std.mem.Allocator, department_id: ?[]const u8) !DeptMemberAndSubDept {
    return root.getService().getSubDepartmentsAndMembers(allocator, department_id);
}

pub fn searchOrganizationUsers(allocator: std.mem.Allocator, keyword: []const u8, page: u32, size: u32) ![]DepartmentMember {
    return root.getService().searchOrganizationUsers(allocator, keyword, page, size);
}

pub fn updateUserBirth(user_id: []const u8, birth_ms: ?i64) !void {
    return root.getService().updateUserBirth(user_id, birth_ms);
}

pub fn getBlockedUserIds(allocator: std.mem.Allocator) ![]const []const u8 {
    return root.getService().getBlockedUserIds(allocator);
}
