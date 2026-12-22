const std = @import("std");
const db_mod = @import("../../modules/db_postgres/service.zig");
const model = @import("model.zig");

const department_columns = "department_id, name, face_url, parent_department_id, order_val, EXTRACT(EPOCH FROM create_time)::bigint, " ++
    "(SELECT COUNT(*) FROM departments WHERE parent_department_id = d.department_id), " ++
    "(SELECT COUNT(*) FROM department_members dm2 JOIN users u2 ON dm2.user_id = u2.user_id WHERE dm2.department_id = d.department_id)";

const member_columns = "dm.user_id, dm.department_id, d.name, u.nickname, u.face_url, dm.position, dm.station, dm.order_val, " ++
    "EXTRACT(EPOCH FROM dm.entry_time)::bigint, EXTRACT(EPOCH FROM dm.termination_time)::bigint, " ++
    "EXTRACT(EPOCH FROM dm.create_time)::bigint";

const org_user_columns = "u.user_id, u.nickname, u.face_url, u.gender, EXTRACT(EPOCH FROM u.birth)::bigint, " ++
    "u.area_code, u.telephone, u.ex, u.app_manager_level, EXTRACT(EPOCH FROM u.create_time)::bigint, " ++
    "COALESCE(dm.department_id, ''), COALESCE(d.name, ''), COALESCE(dm.position, ''), COALESCE(dm.station, ''), " ++
    "COALESCE(dm.order_val, 0), EXTRACT(EPOCH FROM dm.entry_time)::bigint, " ++
    "EXTRACT(EPOCH FROM dm.termination_time)::bigint, COALESCE(EXTRACT(EPOCH FROM dm.create_time)::bigint, 0)";

/// Milliseconds from either a millisecond or a second timestamp. Admin clients
/// send JS epoch milliseconds; API clients may send seconds.
fn normalizeMillis(ts: i64) i64 {
    return if (ts > 0 and ts < 100_000_000_000) ts * 1000 else ts;
}

/// Calendar/timestamp parameter: null (or a non-positive epoch) means "unset".
fn timeParam(v: ?i64) db_mod.QueryParam {
    if (v) |ts| {
        if (ts > 0) return .{ .bigint = normalizeMillis(ts) };
    }
    return .null;
}

fn rowToDepartment(allocator: std.mem.Allocator, row: []const []const u8) !model.Department {
    return .{
        .department_id = try allocator.dupe(u8, row[0]),
        .name = try allocator.dupe(u8, row[1]),
        .face_url = try allocator.dupe(u8, row[2]),
        .parent_department_id = try allocator.dupe(u8, row[3]),
        .order = try std.fmt.parseInt(i32, row[4], 10),
        .create_time = try std.fmt.parseInt(i64, row[5], 10),
        .sub_department_num = try std.fmt.parseInt(i32, row[6], 10),
        .member_num = try std.fmt.parseInt(i32, row[7], 10),
    };
}

fn rowToMember(allocator: std.mem.Allocator, row: []const []const u8) !model.DepartmentMember {
    return .{
        .user_id = try allocator.dupe(u8, row[0]),
        .department_id = try allocator.dupe(u8, row[1]),
        .department_name = try allocator.dupe(u8, row[2]),
        .nickname = try allocator.dupe(u8, row[3]),
        .face_url = try allocator.dupe(u8, row[4]),
        .position = try allocator.dupe(u8, row[5]),
        .station = try allocator.dupe(u8, row[6]),
        .order = try std.fmt.parseInt(i32, row[7], 10),
        .entry_time = if (row[8].len > 0) try std.fmt.parseInt(i64, row[8], 10) else null,
        .termination_time = if (row[9].len > 0) try std.fmt.parseInt(i64, row[9], 10) else null,
        .create_time = if (row[10].len > 0) try std.fmt.parseInt(i64, row[10], 10) else 0,
    };
}

fn rowToOrgUser(allocator: std.mem.Allocator, row: []const []const u8) !model.OrgUserRow {
    return .{
        .user_id = try allocator.dupe(u8, row[0]),
        .nickname = try allocator.dupe(u8, row[1]),
        .face_url = try allocator.dupe(u8, row[2]),
        .gender = try std.fmt.parseInt(i16, row[3], 10),
        .birth = if (row[4].len > 0) try std.fmt.parseInt(i64, row[4], 10) else null,
        .area_code = try allocator.dupe(u8, row[5]),
        .telephone = try allocator.dupe(u8, row[6]),
        .ex = try allocator.dupe(u8, row[7]),
        .app_manager_level = try std.fmt.parseInt(i16, row[8], 10),
        .user_create_time = try std.fmt.parseInt(i64, row[9], 10),
        .department_id = try allocator.dupe(u8, row[10]),
        .department_name = try allocator.dupe(u8, row[11]),
        .position = try allocator.dupe(u8, row[12]),
        .station = try allocator.dupe(u8, row[13]),
        .order = try std.fmt.parseInt(i32, row[14], 10),
        .entry_time = if (row[15].len > 0) try std.fmt.parseInt(i64, row[15], 10) else null,
        .termination_time = if (row[16].len > 0) try std.fmt.parseInt(i64, row[16], 10) else null,
        .member_create_time = if (row[17].len > 0) try std.fmt.parseInt(i64, row[17], 10) else 0,
    };
}

const member_upsert_sql = "INSERT INTO department_members (user_id, department_id, position, station, order_val, entry_time, termination_time, create_time, updated_at) " ++
    "VALUES ($1, $2, COALESCE($3::text, ''), COALESCE($4::text, ''), COALESCE($5::int, 0), " ++
    "CASE WHEN $6::bigint IS NULL THEN NULL ELSE to_timestamp($6::bigint / 1000.0) END, " ++
    "CASE WHEN $7::bigint IS NULL THEN NULL ELSE to_timestamp($7::bigint / 1000.0) END, NOW(), NOW()) " ++
    "ON CONFLICT (user_id, department_id) DO UPDATE SET " ++
    "position = EXCLUDED.position, station = EXCLUDED.station, order_val = EXCLUDED.order_val, " ++
    "entry_time = COALESCE(EXCLUDED.entry_time, department_members.entry_time), " ++
    "termination_time = COALESCE(EXCLUDED.termination_time, department_members.termination_time), " ++
    "updated_at = NOW()";

const member_update_sql = "INSERT INTO department_members (user_id, department_id, position, station, order_val, entry_time, termination_time, create_time, updated_at) " ++
    "VALUES ($1, $2, COALESCE($3::text, ''), COALESCE($4::text, ''), COALESCE($5::int, 0), " ++
    "CASE WHEN $6::bigint IS NULL THEN NULL ELSE to_timestamp($6::bigint / 1000.0) END, " ++
    "CASE WHEN $7::bigint IS NULL THEN NULL ELSE to_timestamp($7::bigint / 1000.0) END, NOW(), NOW()) " ++
    "ON CONFLICT (user_id, department_id) DO UPDATE SET " ++
    "position = COALESCE($3::text, department_members.position), " ++
    "station = COALESCE($4::text, department_members.station), " ++
    "order_val = COALESCE($5::int, department_members.order_val), " ++
    "entry_time = COALESCE(CASE WHEN $6::bigint IS NULL THEN NULL ELSE to_timestamp($6::bigint / 1000.0) END, department_members.entry_time), " ++
    "termination_time = COALESCE(CASE WHEN $7::bigint IS NULL THEN NULL ELSE to_timestamp($7::bigint / 1000.0) END, department_members.termination_time), " ++
    "updated_at = NOW()";

fn memberParams(input: model.DepartmentMemberInput) [7]db_mod.QueryParam {
    return .{
        .{ .string = input.user_id },
        .{ .string = input.department_id },
        .{ .string = input.position },
        .{ .string = input.station },
        if (input.order) |o| .{ .int = o } else .null,
        timeParam(input.entry_time),
        timeParam(input.termination_time),
    };
}

pub const OrganizationPersistence = struct {
    allocator: std.mem.Allocator,
    db: *db_mod.PostgresClient,

    pub fn init(allocator: std.mem.Allocator, db: *db_mod.PostgresClient) OrganizationPersistence {
        return OrganizationPersistence{
            .allocator = allocator,
            .db = db,
        };
    }

    pub fn deinit(self: *OrganizationPersistence) void {
        _ = self;
    }

    /// All currently blocked user IDs (admin panel ban list), in one query so
    /// the organization listing does not run a lookup per row.
    pub fn getBlockedUserIds(self: *OrganizationPersistence, allocator: std.mem.Allocator) ![]const []const u8 {
        const result = self.db.query("SELECT user_id FROM admin_blocks") catch return &[_][]const u8{};
        defer self.freeResult(result);

        var list = std.ArrayList([]const u8).empty;
        defer list.deinit(allocator);
        for (result.rows) |row| {
            if (row.len == 0) continue;
            try list.append(allocator, try allocator.dupe(u8, row[0]));
        }
        return list.toOwnedSlice(allocator);
    }

    fn freeResult(self: *OrganizationPersistence, result: db_mod.QueryResult) void {
        for (result.rows) |row| {
            for (row) |cell| self.allocator.free(cell);
            self.allocator.free(row);
        }
        self.allocator.free(result.rows);
    }

    // ── Organization ──────────────────────────────────────────────

    pub fn getOrganization(self: *OrganizationPersistence) !?model.Organization {
        const sql = "SELECT id, logo_url, name, homepage, introduction, EXTRACT(EPOCH FROM create_time)::bigint FROM organizations ORDER BY create_time LIMIT 1";
        const result = self.db.query(sql) catch return null;
        defer self.freeResult(result);

        if (result.row_count == 0) return null;

        const row = result.rows[0];
        return model.Organization{
            .id = try self.allocator.dupe(u8, row[0]),
            .logo_url = try self.allocator.dupe(u8, row[1]),
            .name = try self.allocator.dupe(u8, row[2]),
            .homepage = try self.allocator.dupe(u8, row[3]),
            .introduction = try self.allocator.dupe(u8, row[4]),
            .create_time = try std.fmt.parseInt(i64, row[5], 10),
        };
    }

    pub fn setOrganization(self: *OrganizationPersistence, input: model.OrganizationUpdateInput) !void {
        const update_sql = "UPDATE organizations SET logo_url = $1, name = $2, homepage = $3, introduction = $4, updated_at = NOW() " ++
            "WHERE id = (SELECT id FROM organizations ORDER BY create_time LIMIT 1) RETURNING id";
        const params = &[_]db_mod.QueryParam{
            .{ .string = input.logo_url },
            .{ .string = input.name },
            .{ .string = input.homepage },
            .{ .string = input.introduction },
        };
        const result = try self.db.queryParams(update_sql, params);
        defer self.freeResult(result);
        if (result.row_count > 0) return;

        const insert_sql = "INSERT INTO organizations (logo_url, name, homepage, introduction, create_time, updated_at) VALUES ($1, $2, $3, $4, NOW(), NOW())";
        _ = try self.db.execParams(insert_sql, params);
    }

    // ── Departments ───────────────────────────────────────────────

    pub fn getDepartments(self: *OrganizationPersistence, allocator: std.mem.Allocator, department_ids: ?[]const []const u8) ![]model.Department {
        var result: db_mod.QueryResult = undefined;
        if (department_ids) |ids| {
            if (ids.len > 0) {
                const sql = "SELECT " ++ department_columns ++ " FROM departments d WHERE department_id = ANY($1) ORDER BY order_val, department_id";
                const params = &[_]db_mod.QueryParam{.{ .string_array = ids }};
                result = try self.db.queryParams(sql, params);
            } else {
                result = try self.db.query("SELECT " ++ department_columns ++ " FROM departments d ORDER BY order_val, department_id");
            }
        } else {
            result = try self.db.query("SELECT " ++ department_columns ++ " FROM departments d ORDER BY order_val, department_id");
        }
        defer self.freeResult(result);

        var list = std.ArrayList(model.Department).empty;
        defer list.deinit(allocator);
        for (result.rows) |row| {
            try list.append(allocator, try rowToDepartment(allocator, row));
        }
        return list.toOwnedSlice(allocator);
    }

    pub fn getAllDepartments(self: *OrganizationPersistence, allocator: std.mem.Allocator) ![]model.Department {
        return self.getDepartments(allocator, null);
    }

    pub fn getDepartment(self: *OrganizationPersistence, allocator: std.mem.Allocator, department_id: []const u8) !?model.Department {
        if (department_id.len == 0) return null;
        const sql = "SELECT " ++ department_columns ++ " FROM departments d WHERE department_id = $1";
        const params = &[_]db_mod.QueryParam{.{ .string = department_id }};
        const result = try self.db.queryParams(sql, params);
        defer self.freeResult(result);
        if (result.row_count == 0) return null;
        return try rowToDepartment(allocator, result.rows[0]);
    }

    pub fn getSubDepartments(self: *OrganizationPersistence, allocator: std.mem.Allocator, parent_department_id: []const u8) ![]model.Department {
        const sql = "SELECT " ++ department_columns ++ " FROM departments d WHERE parent_department_id = $1 ORDER BY order_val, department_id";
        const params = &[_]db_mod.QueryParam{.{ .string = parent_department_id }};
        const result = try self.db.queryParams(sql, params);
        defer self.freeResult(result);

        var list = std.ArrayList(model.Department).empty;
        defer list.deinit(allocator);
        for (result.rows) |row| {
            try list.append(allocator, try rowToDepartment(allocator, row));
        }
        return list.toOwnedSlice(allocator);
    }

    pub fn departmentExists(self: *OrganizationPersistence, department_id: []const u8) !bool {
        if (department_id.len == 0) return true;
        const sql = "SELECT 1 FROM departments WHERE department_id = $1";
        const params = &[_]db_mod.QueryParam{.{ .string = department_id }};
        const result = try self.db.queryParams(sql, params);
        defer self.freeResult(result);
        return result.row_count > 0;
    }

    pub fn findDepartmentByName(self: *OrganizationPersistence, allocator: std.mem.Allocator, name: []const u8, parent_department_id: []const u8) !?model.Department {
        const sql = "SELECT " ++ department_columns ++ " FROM departments d WHERE name = $1 AND parent_department_id = $2 ORDER BY order_val, department_id LIMIT 1";
        const params = &[_]db_mod.QueryParam{ .{ .string = name }, .{ .string = parent_department_id } };
        const result = try self.db.queryParams(sql, params);
        defer self.freeResult(result);
        if (result.row_count == 0) return null;
        return try rowToDepartment(allocator, result.rows[0]);
    }

    pub fn createDepartment(self: *OrganizationPersistence, input: model.DepartmentCreateInput) ![]const u8 {
        const department_id = if (input.department_id) |id|
            try self.allocator.dupe(u8, id)
        else
            try model.generateDepartmentID(self.allocator);
        errdefer self.allocator.free(department_id);

        const sql = "INSERT INTO departments (department_id, name, face_url, parent_department_id, order_val, create_time, updated_at) " ++
            "VALUES ($1, $2, $3, $4, COALESCE($5::int, (SELECT COALESCE(MAX(order_val) + 1, 0) FROM departments WHERE parent_department_id = $6)), NOW(), NOW())";
        const params = &[_]db_mod.QueryParam{
            .{ .string = department_id },
            .{ .string = input.name },
            .{ .string = input.face_url },
            .{ .string = input.parent_department_id },
            if (input.order) |o| .{ .int = o } else .null,
            .{ .string = input.parent_department_id },
        };
        _ = try self.db.execParams(sql, params);
        return department_id;
    }

    pub fn updateDepartment(self: *OrganizationPersistence, input: model.DepartmentUpdateInput) !bool {
        const sql = "UPDATE departments SET name = COALESCE($2::text, name), face_url = COALESCE($3::text, face_url), " ++
            "parent_department_id = COALESCE($4::text, parent_department_id), order_val = COALESCE($5::int, order_val), updated_at = NOW() " ++
            "WHERE department_id = $1";
        const params = &[_]db_mod.QueryParam{
            .{ .string = input.department_id },
            if (input.name) |v| .{ .string = v } else .null,
            if (input.face_url) |v| .{ .string = v } else .null,
            if (input.parent_department_id) |v| .{ .string = v } else .null,
            if (input.order) |v| .{ .int = v } else .null,
        };
        const affected = try self.db.execParams(sql, params);
        return affected > 0;
    }

    /// Deletes the given departments and their whole subtree. Memberships are
    /// removed by the `department_members` foreign-key cascade.
    pub fn deleteDepartments(self: *OrganizationPersistence, department_ids: []const []const u8) !usize {
        if (department_ids.len == 0) return 0;
        const sql = "WITH RECURSIVE subtree AS (" ++
            "SELECT department_id FROM departments WHERE department_id = ANY($1) " ++
            "UNION ALL SELECT d.department_id FROM departments d JOIN subtree s ON d.parent_department_id = s.department_id" ++
            ") DELETE FROM departments WHERE department_id IN (SELECT department_id FROM subtree)";
        const params = &[_]db_mod.QueryParam{.{ .string_array = department_ids }};
        return self.db.execParams(sql, params);
    }

    /// Reorders `department_id` to sit immediately before `next_department_id`
    /// among its siblings (empty next = move to the end).
    pub fn sortDepartment(self: *OrganizationPersistence, department_id: []const u8, next_department_id: []const u8) !void {
        const department = (try self.getDepartment(self.allocator, department_id)) orelse return error.DepartmentNotFound;
        const siblings = try self.getSubDepartments(self.allocator, department.parent_department_id);

        var ordered = std.ArrayList([]const u8).empty;
        defer ordered.deinit(self.allocator);
        for (siblings) |s| {
            if (!std.mem.eql(u8, s.department_id, department_id)) {
                try ordered.append(self.allocator, s.department_id);
            }
        }

        var insert_at: usize = ordered.items.len;
        if (next_department_id.len > 0) {
            insert_at = ordered.items.len;
            for (ordered.items, 0..) |id, i| {
                if (std.mem.eql(u8, id, next_department_id)) {
                    insert_at = i;
                    break;
                }
            } else {
                return error.DepartmentNotFound;
            }
        }
        try ordered.insert(self.allocator, insert_at, department_id);

        var tx = try self.db.begin();
        errdefer tx.rollback();
        for (ordered.items, 0..) |id, i| {
            const sql = "UPDATE departments SET order_val = $2, updated_at = NOW() WHERE department_id = $1";
            _ = try tx.execParams(sql, &[_]db_mod.QueryParam{ .{ .string = id }, .{ .int = @intCast(i) } });
        }
        try tx.commit();
    }

    // ── Department members ────────────────────────────────────────

    pub fn getDepartmentMembers(self: *OrganizationPersistence, allocator: std.mem.Allocator, department_id: []const u8) ![]model.DepartmentMember {
        const sql = "SELECT " ++ member_columns ++ " FROM department_members dm " ++
            "JOIN users u ON dm.user_id = u.user_id JOIN departments d ON dm.department_id = d.department_id " ++
            "WHERE dm.department_id = $1 ORDER BY dm.order_val, dm.user_id";
        const params = &[_]db_mod.QueryParam{.{ .string = department_id }};
        const result = try self.db.queryParams(sql, params);
        defer self.freeResult(result);

        var list = std.ArrayList(model.DepartmentMember).empty;
        defer list.deinit(allocator);
        for (result.rows) |row| {
            try list.append(allocator, try rowToMember(allocator, row));
        }
        return list.toOwnedSlice(allocator);
    }

    pub fn addDepartmentMember(self: *OrganizationPersistence, input: model.DepartmentMemberInput) !void {
        const params = memberParams(input);
        _ = try self.db.execParams(member_upsert_sql, &params);
    }

    pub fn updateDepartmentMember(self: *OrganizationPersistence, input: model.DepartmentMemberUpdateInput) !void {
        const params = [7]db_mod.QueryParam{
            .{ .string = input.user_id },
            .{ .string = input.department_id },
            if (input.position) |v| .{ .string = v } else .null,
            if (input.station) |v| .{ .string = v } else .null,
            if (input.order) |v| .{ .int = v } else .null,
            timeParam(input.entry_time),
            timeParam(input.termination_time),
        };
        _ = try self.db.execParams(member_update_sql, &params);
    }

    pub fn removeDepartmentMember(self: *OrganizationPersistence, user_id: []const u8, department_id: []const u8) !usize {
        const sql = "DELETE FROM department_members WHERE user_id = $1 AND department_id = $2";
        return self.db.execParams(sql, &[_]db_mod.QueryParam{ .{ .string = user_id }, .{ .string = department_id } });
    }

    /// Delete every department membership of a user (organization-user
    /// deletion cascade step 1, mirroring Go `DeleteUserInAllDepartment`).
    pub fn removeUserFromAllDepartments(self: *OrganizationPersistence, user_id: []const u8) !usize {
        const sql = "DELETE FROM department_members WHERE user_id = $1";
        return self.db.execParams(sql, &[_]db_mod.QueryParam{.{ .string = user_id }});
    }

    /// Moves a member from `current_department_id` (when given) to
    /// `department_id` atomically.
    pub fn moveDepartmentMember(self: *OrganizationPersistence, input: model.MoveMemberInput) !void {
        var tx = try self.db.begin();
        errdefer tx.rollback();

        if (input.current_department_id) |current| {
            if (current.len > 0 and !std.mem.eql(u8, current, input.department_id)) {
                _ = try tx.execParams(
                    "DELETE FROM department_members WHERE user_id = $1 AND department_id = $2",
                    &[_]db_mod.QueryParam{ .{ .string = input.user_id }, .{ .string = current } },
                );
            }
        }

        const params = [_]db_mod.QueryParam{
            .{ .string = input.user_id },
            .{ .string = input.department_id },
            if (input.position) |v| .{ .string = v } else .null,
            if (input.station) |v| .{ .string = v } else .null,
            .null,
            .null,
            .null,
        };
        _ = try tx.execParams(member_update_sql, &params);
        try tx.commit();
    }

    pub fn getUsersInDepartments(self: *OrganizationPersistence, allocator: std.mem.Allocator, user_ids: []const []const u8) ![]model.DepartmentMember {
        if (user_ids.len == 0) return &[_]model.DepartmentMember{};

        const sql = "SELECT " ++ member_columns ++ " FROM department_members dm " ++
            "JOIN users u ON dm.user_id = u.user_id JOIN departments d ON dm.department_id = d.department_id " ++
            "WHERE dm.user_id = ANY($1) ORDER BY dm.order_val, dm.user_id";
        const params = &[_]db_mod.QueryParam{.{ .string_array = user_ids }};
        const result = try self.db.queryParams(sql, params);
        defer self.freeResult(result);

        var list = std.ArrayList(model.DepartmentMember).empty;
        defer list.deinit(allocator);
        for (result.rows) |row| {
            try list.append(allocator, try rowToMember(allocator, row));
        }
        return list.toOwnedSlice(allocator);
    }

    // ── Organization users (membership-aware joins) ───────────────

    pub fn getOrganizationUsers(
        self: *OrganizationPersistence,
        allocator: std.mem.Allocator,
        department_id: ?[]const u8,
        user_ids: ?[]const []const u8,
    ) ![]model.OrgUserRow {
        var result: db_mod.QueryResult = undefined;
        if (department_id) |dept| {
            if (dept.len > 0) {
                const sql = "SELECT " ++ org_user_columns ++ " FROM department_members dm " ++
                    "JOIN users u ON dm.user_id = u.user_id JOIN departments d ON dm.department_id = d.department_id " ++
                    "WHERE dm.department_id = $1 ORDER BY u.create_time DESC, u.user_id, dm.order_val";
                result = try self.db.queryParams(sql, &[_]db_mod.QueryParam{.{ .string = dept }});
            } else {
                result = try self.db.query("SELECT " ++ org_user_columns ++ " FROM users u " ++
                    "LEFT JOIN department_members dm ON dm.user_id = u.user_id " ++
                    "LEFT JOIN departments d ON d.department_id = dm.department_id " ++
                    "ORDER BY u.create_time DESC, u.user_id, dm.order_val");
            }
        } else if (user_ids) |ids| {
            if (ids.len == 0) return &[_]model.OrgUserRow{};
            const sql = "SELECT " ++ org_user_columns ++ " FROM users u " ++
                "LEFT JOIN department_members dm ON dm.user_id = u.user_id " ++
                "LEFT JOIN departments d ON d.department_id = dm.department_id " ++
                "WHERE u.user_id = ANY($1) ORDER BY u.create_time DESC, u.user_id, dm.order_val";
            result = try self.db.queryParams(sql, &[_]db_mod.QueryParam{.{ .string_array = ids }});
        } else {
            result = try self.db.query("SELECT " ++ org_user_columns ++ " FROM users u " ++
                "LEFT JOIN department_members dm ON dm.user_id = u.user_id " ++
                "LEFT JOIN departments d ON d.department_id = dm.department_id " ++
                "ORDER BY u.create_time DESC, u.user_id, dm.order_val");
        }
        defer self.freeResult(result);

        var list = std.ArrayList(model.OrgUserRow).empty;
        defer list.deinit(allocator);
        for (result.rows) |row| {
            try list.append(allocator, try rowToOrgUser(allocator, row));
        }
        return list.toOwnedSlice(allocator);
    }

    // ── Existing grouped read (kept for /organization/department/child) ──

    pub fn getSubDepartmentsAndMembers(self: *OrganizationPersistence, allocator: std.mem.Allocator, department_id: ?[]const u8) !model.DeptMemberAndSubDept {
        const dept_id = if (department_id) |id| if (id.len > 0) id else "dept_root" else "dept_root";

        const department = (try self.getDepartment(allocator, dept_id)) orelse model.Department{
            .department_id = try allocator.dupe(u8, dept_id),
            .name = try allocator.dupe(u8, ""),
            .face_url = try allocator.dupe(u8, ""),
            .parent_department_id = try allocator.dupe(u8, ""),
            .order = 0,
            .create_time = 0,
            .sub_department_num = 0,
            .member_num = 0,
        };

        const members = self.getDepartmentMembers(allocator, dept_id) catch &[_]model.DepartmentMember{};
        const sub_departments = self.getSubDepartments(allocator, dept_id) catch &[_]model.Department{};

        var parent_list = std.ArrayList(model.Department).empty;
        defer parent_list.deinit(allocator);

        var current_parent_id = department.parent_department_id;
        var depth: usize = 0;
        while (current_parent_id.len > 0 and depth < 32) : (depth += 1) {
            const parent = (try self.getDepartment(allocator, current_parent_id)) orelse break;
            try parent_list.append(allocator, parent);
            current_parent_id = parent.parent_department_id;
        }

        return model.DeptMemberAndSubDept{
            .department = department,
            .members = members,
            .sub_departments = sub_departments,
            .parents = try parent_list.toOwnedSlice(allocator),
        };
    }

    pub fn searchOrganizationUsers(self: *OrganizationPersistence, allocator: std.mem.Allocator, keyword: []const u8, page: u32, size: u32) ![]model.DepartmentMember {
        const offset = (if (page > 0) page - 1 else 0) * size;
        const sql = "SELECT " ++ member_columns ++ " FROM department_members dm " ++
            "JOIN users u ON dm.user_id = u.user_id JOIN departments d ON dm.department_id = d.department_id " ++
            "WHERE u.nickname LIKE '%' || $1 || '%' ORDER BY dm.order_val, dm.user_id LIMIT $2 OFFSET $3";
        const params = &[_]db_mod.QueryParam{
            .{ .string = keyword },
            .{ .int = size },
            .{ .int = offset },
        };
        const result = try self.db.queryParams(sql, params);
        defer self.freeResult(result);

        var list = std.ArrayList(model.DepartmentMember).empty;
        defer list.deinit(allocator);
        for (result.rows) |row| {
            try list.append(allocator, try rowToMember(allocator, row));
        }
        return list.toOwnedSlice(allocator);
    }

    /// Updates `users.birth` with a correctly-typed timestamptz parameter.
    /// (The generic user update path passes an integer straight into the
    /// timestamptz column, which PostgreSQL rejects.)
    pub fn updateUserBirth(self: *OrganizationPersistence, user_id: []const u8, birth_ms: ?i64) !void {
        const sql = "UPDATE users SET birth = CASE WHEN $2::bigint IS NULL THEN NULL ELSE to_timestamp($2::bigint / 1000.0) END, updated_at = NOW() WHERE user_id = $1";
        const params = &[_]db_mod.QueryParam{
            .{ .string = user_id },
            timeParam(birth_ms),
        };
        _ = try self.db.execParams(sql, params);
    }
};
