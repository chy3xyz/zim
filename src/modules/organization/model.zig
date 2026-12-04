const std = @import("std");
const core = @import("core");

pub const Organization = struct {
    id: []const u8,
    logo_url: []const u8,
    name: []const u8,
    homepage: []const u8,
    introduction: []const u8,
    create_time: i64,
};

pub const Department = struct {
    department_id: []const u8,
    name: []const u8,
    face_url: []const u8,
    parent_department_id: []const u8,
    order: i32,
    create_time: i64,
    sub_department_num: i32,
    member_num: i32,
};

pub const DepartmentMember = struct {
    user_id: []const u8,
    department_id: []const u8,
    department_name: []const u8,
    nickname: []const u8,
    face_url: []const u8,
    position: []const u8,
    station: []const u8,
    order: i32,
    entry_time: ?i64,
    termination_time: ?i64,
    create_time: i64 = 0,
};

pub const DeptMemberAndSubDept = struct {
    department: Department,
    members: []const DepartmentMember,
    sub_departments: []const Department,
    parents: []const Department,
};

/// A user joined with all of their department memberships. Users without a
/// department produce exactly one row with an empty `department_id`, so the
/// admin panel can still list every account.
pub const OrgUserRow = struct {
    user_id: []const u8,
    nickname: []const u8,
    face_url: []const u8,
    gender: i16,
    birth: ?i64,
    area_code: []const u8,
    telephone: []const u8,
    ex: []const u8,
    app_manager_level: i16,
    user_create_time: i64,
    department_id: []const u8,
    department_name: []const u8,
    position: []const u8,
    station: []const u8,
    order: i32,
    entry_time: ?i64,
    termination_time: ?i64,
    member_create_time: i64,
};

pub const OrganizationUpdateInput = struct {
    logo_url: []const u8 = "",
    name: []const u8 = "",
    homepage: []const u8 = "",
    introduction: []const u8 = "",
};

pub const DepartmentCreateInput = struct {
    department_id: ?[]const u8 = null,
    name: []const u8,
    face_url: []const u8 = "",
    parent_department_id: []const u8 = "",
    order: ?i32 = null,
};

pub const DepartmentUpdateInput = struct {
    department_id: []const u8,
    name: ?[]const u8 = null,
    face_url: ?[]const u8 = null,
    parent_department_id: ?[]const u8 = null,
    order: ?i32 = null,
};

pub const DepartmentMemberInput = struct {
    user_id: []const u8,
    department_id: []const u8,
    position: []const u8 = "",
    station: []const u8 = "",
    order: ?i32 = null,
    entry_time: ?i64 = null,
    termination_time: ?i64 = null,
};

pub const MoveMemberInput = struct {
    user_id: []const u8,
    department_id: []const u8,
    current_department_id: ?[]const u8 = null,
    position: ?[]const u8 = null,
    station: ?[]const u8 = null,
};

pub const DepartmentMemberUpdateInput = struct {
    user_id: []const u8,
    department_id: []const u8,
    position: ?[]const u8 = null,
    station: ?[]const u8 = null,
    order: ?i32 = null,
    entry_time: ?i64 = null,
    termination_time: ?i64 = null,
};

/// RFC 4122 v4 department identifier (UUID-shaped, like Go open-im-chat).
pub fn generateDepartmentID(allocator: std.mem.Allocator) ![]const u8 {
    var bytes: [16]u8 = undefined;
    core.secureRandomBytes(&bytes);
    bytes[6] = (bytes[6] & 0x0F) | 0x40;
    bytes[8] = (bytes[8] & 0x3F) | 0x80;
    return try std.fmt.allocPrint(allocator, "{x:0>8}-{x:0>4}-4{x:0>3}-{x:0>4}-{x:0>12}", .{
        std.mem.readInt(u32, bytes[0..4], .big),
        std.mem.readInt(u16, bytes[4..6], .big),
        std.mem.readInt(u16, bytes[6..8], .big),
        std.mem.readInt(u16, bytes[8..10], .big),
        std.mem.readInt(u48, bytes[10..16], .big),
    });
}
