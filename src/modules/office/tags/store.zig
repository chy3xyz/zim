const std = @import("std");
const db_mod = @import("../../db_postgres/service.zig");
const zent = @import("zent");
const zent_db = @import("../../../zent_db.zig");
const model = @import("../contracts/model.zig");

fn freeResult(allocator: std.mem.Allocator, result: db_mod.QueryResult) void {
    for (result.rows) |row| {
        for (row) |cell| allocator.free(cell);
        _ = allocator.free(row);
    }
    _ = allocator.free(result.rows);
}

/// tags 表行 DTO（model.Tag 的 user_id_list 非列字段，成员经 tag_members 子查询填充）。
const TagRow = struct {
    id: []const u8,
    user_id: []const u8,
    tag_name: []const u8,
    create_time: i64,
};

pub const TagStore = struct {
    allocator: std.mem.Allocator,
    db: *db_mod.PostgresClient,

    pub fn init(allocator: std.mem.Allocator, db: *db_mod.PostgresClient) TagStore {
        return .{ .allocator = allocator, .db = db };
    }

    pub fn deinit(self: *TagStore) void {
        _ = self;
    }

    pub fn getTags(self: *TagStore, allocator: std.mem.Allocator, user_id: []const u8) ![]model.Tag {
        if (zent_db.getDriver()) |drv| {
            var rows = zent.sql_scan.queryAll(
                TagRow,
                allocator,
                drv,
                "SELECT id::text AS id, user_id, tag_name, EXTRACT(EPOCH FROM create_time)::bigint AS create_time FROM tags WHERE user_id = $1 ORDER BY create_time DESC",
                &.{.{ .string = user_id }},
            ) catch return &[_]model.Tag{};
            // Ownership: scanned strings transfer into the returned Tags
            // (caller-scoped lifetime, same contract as the legacy branch);
            // only the list buffers are released here.
            defer rows.deinit();
            const MemberRow = struct { user_id: []const u8 };
            var list = std.ArrayList(model.Tag).empty;
            for (rows.items) |r| {
                var user_id_list = std.ArrayList([]const u8).empty;
                var members = zent.sql_scan.queryAll(
                    MemberRow,
                    allocator,
                    drv,
                    "SELECT user_id FROM tag_members WHERE tag_id = $1",
                    &.{.{ .string = r.id }},
                ) catch continue; // member query failure skips the tag (legacy behavior)
                defer members.deinit();
                for (members.items) |m| try user_id_list.append(allocator, m.user_id);
                try list.append(allocator, model.Tag{
                    .id = r.id,
                    .user_id = r.user_id,
                    .tag_name = r.tag_name,
                    .user_id_list = try user_id_list.toOwnedSlice(allocator),
                    .create_time = r.create_time,
                });
            }
            return list.toOwnedSlice(allocator);
        }
        const sql = "SELECT id::text, user_id, tag_name, EXTRACT(EPOCH FROM create_time)::bigint FROM tags WHERE user_id = $1 ORDER BY create_time DESC";
        const params = &[_]db_mod.QueryParam{.{ .string = user_id }};
        const result = self.db.queryParams(sql, params) catch return &[_]model.Tag{};
        defer freeResult(self.allocator, result);

        var list = std.ArrayList(model.Tag).empty;
        for (result.rows) |row| {
            const tag_id = try allocator.dupe(u8, row[0]);
            var user_id_list = std.ArrayList([]const u8).empty;
            // Get members for this tag
            const member_sql = "SELECT user_id FROM tag_members WHERE tag_id = $1";
            const member_params = &[_]db_mod.QueryParam{.{ .string = tag_id }};
            const member_result = self.db.queryParams(member_sql, member_params) catch {
                allocator.free(tag_id);
                continue;
            };
            defer freeResult(self.allocator, member_result);
            for (member_result.rows) |mrow| {
                try user_id_list.append(allocator, try allocator.dupe(u8, mrow[0]));
            }
            try list.append(allocator, model.Tag{
                .id = tag_id,
                .user_id = try allocator.dupe(u8, row[1]),
                .tag_name = try allocator.dupe(u8, row[2]),
                .user_id_list = try user_id_list.toOwnedSlice(allocator),
                .create_time = std.fmt.parseInt(i64, row[3], 10) catch 0,
            });
        }
        return list.toOwnedSlice(allocator);
    }

    pub fn createTag(self: *TagStore, input: model.TagCreateInput) !model.Tag {
        if (zent_db.getDriver()) |drv| {
            const row = (zent.sql_scan.queryOne(
                TagRow,
                self.allocator,
                drv,
                "INSERT INTO tags (user_id, tag_name) VALUES ($1, $2) RETURNING id::text AS id, user_id, tag_name, EXTRACT(EPOCH FROM create_time)::bigint AS create_time",
                &.{ .{ .string = input.user_id }, .{ .string = input.tag_name } },
            ) catch return error.InsertFailed) orelse return error.InsertFailed;
            // Add members. A partially-populated tag is incorrect state, so a
            // failed insert propagates instead of returning a tag that
            // silently lost recipients.
            for (input.user_ids) |uid| {
                _ = try drv.exec("INSERT INTO tag_members (tag_id, user_id) VALUES ($1, $2) ON CONFLICT DO NOTHING", &.{ .{ .string = row.id }, .{ .string = uid } });
            }
            var user_id_list = std.ArrayList([]const u8).empty;
            for (input.user_ids) |uid| {
                try user_id_list.append(self.allocator, uid);
            }
            return model.Tag{
                .id = row.id,
                .user_id = row.user_id,
                .tag_name = row.tag_name,
                .user_id_list = try user_id_list.toOwnedSlice(self.allocator),
                .create_time = row.create_time,
            };
        }
        const sql = "INSERT INTO tags (user_id, tag_name) VALUES ($1, $2) RETURNING id::text, user_id, tag_name, EXTRACT(EPOCH FROM create_time)::bigint";
        const params = &[_]db_mod.QueryParam{ .{ .string = input.user_id }, .{ .string = input.tag_name } };
        const result = try self.db.queryParams(sql, params);
        defer freeResult(self.allocator, result);
        if (result.row_count == 0) return error.InsertFailed;
        const row = result.rows[0];
        const tag_id = try self.allocator.dupe(u8, row[0]);
        // Add members
        for (input.user_ids) |uid| {
            const m_sql = "INSERT INTO tag_members (tag_id, user_id) VALUES ($1, $2) ON CONFLICT DO NOTHING";
            const m_params = &[_]db_mod.QueryParam{ .{ .string = tag_id }, .{ .string = uid } };
            _ = try self.db.execParams(m_sql, m_params);
        }
        var user_id_list = std.ArrayList([]const u8).empty;
        for (input.user_ids) |uid| {
            try user_id_list.append(self.allocator, try self.allocator.dupe(u8, uid));
        }
        return model.Tag{
            .id = tag_id,
            .user_id = try self.allocator.dupe(u8, row[1]),
            .tag_name = try self.allocator.dupe(u8, row[2]),
            .user_id_list = try user_id_list.toOwnedSlice(self.allocator),
            .create_time = std.fmt.parseInt(i64, row[3], 10) catch 0,
        };
    }

    pub fn deleteTag(self: *TagStore, tag_id: []const u8) !bool {
        if (zent_db.getDriver()) |drv| {
            const res = drv.exec("DELETE FROM tags WHERE id = $1", &.{.{ .string = tag_id }}) catch return false;
            return res.rows_affected > 0;
        }
        const sql = "DELETE FROM tags WHERE id = $1";
        const params = &[_]db_mod.QueryParam{.{ .string = tag_id }};
        const r = try self.db.execParams(sql, params);
        return r > 0;
    }

    pub fn updateTag(self: *TagStore, input: model.TagUpdateInput) !bool {
        if (zent_db.getDriver()) |drv| {
            if (input.tag_name) |name| {
                _ = try drv.exec("UPDATE tags SET tag_name = $1 WHERE id = $2", &.{ .{ .string = name }, .{ .string = input.tag_id } });
            }
            for (input.add_user_ids) |uid| {
                _ = try drv.exec("INSERT INTO tag_members (tag_id, user_id) VALUES ($1, $2) ON CONFLICT DO NOTHING", &.{ .{ .string = input.tag_id }, .{ .string = uid } });
            }
            for (input.del_user_ids) |uid| {
                _ = try drv.exec("DELETE FROM tag_members WHERE tag_id = $1 AND user_id = $2", &.{ .{ .string = input.tag_id }, .{ .string = uid } });
            }
            return true;
        }
        if (input.tag_name) |name| {
            const sql = "UPDATE tags SET tag_name = $1 WHERE id = $2";
            const params = &[_]db_mod.QueryParam{ .{ .string = name }, .{ .string = input.tag_id } };
            _ = try self.db.execParams(sql, params);
        }
        for (input.add_user_ids) |uid| {
            const sql = "INSERT INTO tag_members (tag_id, user_id) VALUES ($1, $2) ON CONFLICT DO NOTHING";
            const params = &[_]db_mod.QueryParam{ .{ .string = input.tag_id }, .{ .string = uid } };
            _ = try self.db.execParams(sql, params);
        }
        for (input.del_user_ids) |uid| {
            const sql = "DELETE FROM tag_members WHERE tag_id = $1 AND user_id = $2";
            const params = &[_]db_mod.QueryParam{ .{ .string = input.tag_id }, .{ .string = uid } };
            _ = try self.db.execParams(sql, params);
        }
        return true;
    }
};
