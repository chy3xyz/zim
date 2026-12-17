const std = @import("std");
const model = @import("model.zig");
const persistence = @import("persistence.zig");

pub const OrganizationService = struct {
    allocator: std.mem.Allocator,
    pers: persistence.OrganizationPersistence,

    pub fn init(allocator: std.mem.Allocator, db: anytype) OrganizationService {
        return .{
            .allocator = allocator,
            .pers = persistence.OrganizationPersistence.init(allocator, db),
        };
    }

    // ── Organization ──────────────────────────────────────────────

    pub fn getOrganization(self: *OrganizationService) !?model.Organization {
        return self.pers.getOrganization();
    }

    pub fn setOrganization(self: *OrganizationService, input: model.OrganizationUpdateInput) !void {
        return self.pers.setOrganization(input);
    }

    // ── Departments ───────────────────────────────────────────────

    pub fn getDepartments(self: *OrganizationService, allocator: std.mem.Allocator, department_ids: ?[]const []const u8) ![]model.Department {
        return self.pers.getDepartments(allocator, department_ids);
    }

    pub fn getAllDepartments(self: *OrganizationService, allocator: std.mem.Allocator) ![]model.Department {
        return self.pers.getAllDepartments(allocator);
    }

    pub fn getDepartment(self: *OrganizationService, allocator: std.mem.Allocator, department_id: []const u8) !?model.Department {
        return self.pers.getDepartment(allocator, department_id);
    }

    pub fn getSubDepartments(self: *OrganizationService, allocator: std.mem.Allocator, parent_department_id: []const u8) ![]model.Department {
        return self.pers.getSubDepartments(allocator, parent_department_id);
    }

    pub fn createDepartment(self: *OrganizationService, input: model.DepartmentCreateInput) ![]const u8 {
        if (input.name.len == 0) return error.DepartmentNameRequired;
        if (!try self.pers.departmentExists(input.parent_department_id)) return error.ParentDepartmentNotFound;
        return self.pers.createDepartment(input);
    }

    pub fn updateDepartment(self: *OrganizationService, input: model.DepartmentUpdateInput) !bool {
        const existing = (try self.pers.getDepartment(self.allocator, input.department_id)) orelse return error.DepartmentNotFound;
        if (input.name) |name| {
            if (name.len == 0) return error.DepartmentNameRequired;
        }
        if (input.parent_department_id) |new_parent| {
            if (!std.mem.eql(u8, new_parent, existing.parent_department_id)) {
                if (!try self.pers.departmentExists(new_parent)) return error.ParentDepartmentNotFound;
                if (!std.mem.eql(u8, new_parent, "")) {
                    // Refuse to re-parent a department under one of its own descendants.
                    var cursor = new_parent;
                    var depth: usize = 0;
                    while (cursor.len > 0 and depth < 64) : (depth += 1) {
                        if (std.mem.eql(u8, cursor, input.department_id)) return error.DepartmentCycle;
                        const parent = (try self.pers.getDepartment(self.allocator, cursor)) orelse break;
                        cursor = parent.parent_department_id;
                    }
                }
            }
        }
        return self.pers.updateDepartment(input);
    }

    pub fn deleteDepartments(self: *OrganizationService, department_ids: []const []const u8) !usize {
        return self.pers.deleteDepartments(department_ids);
    }

    pub fn sortDepartment(self: *OrganizationService, department_id: []const u8, next_department_id: []const u8) !void {
        return self.pers.sortDepartment(department_id, next_department_id);
    }

    // ── Department members ────────────────────────────────────────

    pub fn getDepartmentMembers(self: *OrganizationService, allocator: std.mem.Allocator, department_id: []const u8) ![]model.DepartmentMember {
        return self.pers.getDepartmentMembers(allocator, department_id);
    }

    pub fn addDepartmentMember(self: *OrganizationService, input: model.DepartmentMemberInput) !void {
        if (!try self.pers.departmentExists(input.department_id)) return error.DepartmentNotFound;
        return self.pers.addDepartmentMember(input);
    }

    pub fn updateDepartmentMember(self: *OrganizationService, input: model.DepartmentMemberUpdateInput) !void {
        if (!try self.pers.departmentExists(input.department_id)) return error.DepartmentNotFound;
        return self.pers.updateDepartmentMember(input);
    }

    pub fn removeDepartmentMember(self: *OrganizationService, user_id: []const u8, department_id: []const u8) !usize {
        return self.pers.removeDepartmentMember(user_id, department_id);
    }

    pub fn removeUserFromAllDepartments(self: *OrganizationService, user_id: []const u8) !usize {
        return self.pers.removeUserFromAllDepartments(user_id);
    }

    pub fn moveDepartmentMember(self: *OrganizationService, input: model.MoveMemberInput) !void {
        if (!try self.pers.departmentExists(input.department_id)) return error.DepartmentNotFound;
        if (input.current_department_id) |current| {
            if (current.len > 0 and !try self.pers.departmentExists(current)) return error.DepartmentNotFound;
        }
        return self.pers.moveDepartmentMember(input);
    }

    // ── Users ─────────────────────────────────────────────────────

    pub fn getUsersInDepartments(self: *OrganizationService, allocator: std.mem.Allocator, user_ids: []const []const u8) ![]model.DepartmentMember {
        return self.pers.getUsersInDepartments(allocator, user_ids);
    }

    pub fn getOrganizationUsers(
        self: *OrganizationService,
        allocator: std.mem.Allocator,
        department_id: ?[]const u8,
        user_ids: ?[]const []const u8,
    ) ![]model.OrgUserRow {
        return self.pers.getOrganizationUsers(allocator, department_id, user_ids);
    }

    pub fn getSubDepartmentsAndMembers(self: *OrganizationService, allocator: std.mem.Allocator, department_id: ?[]const u8) !model.DeptMemberAndSubDept {
        return self.pers.getSubDepartmentsAndMembers(allocator, department_id);
    }

    pub fn searchOrganizationUsers(self: *OrganizationService, allocator: std.mem.Allocator, keyword: []const u8, page: u32, size: u32) ![]model.DepartmentMember {
        return self.pers.searchOrganizationUsers(allocator, keyword, page, size);
    }

    pub fn updateUserBirth(self: *OrganizationService, user_id: []const u8, birth_ms: ?i64) !void {
        return self.pers.updateUserBirth(user_id, birth_ms);
    }

    pub fn getBlockedUserIds(self: *OrganizationService, allocator: std.mem.Allocator) ![]const []const u8 {
        return self.pers.getBlockedUserIds(allocator);
    }
};
