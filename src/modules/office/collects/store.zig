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

pub const CollectStore = struct {
    allocator: std.mem.Allocator,
    db: *db_mod.PostgresClient,

    pub fn init(allocator: std.mem.Allocator, db: *db_mod.PostgresClient) CollectStore {
        return .{ .allocator = allocator, .db = db };
    }

    pub fn deinit(self: *CollectStore) void {
        _ = self;
    }

    pub fn addCollect(self: *CollectStore, user_id: []const u8, collect_type: []const u8, content: []const u8, uuid: []const u8) !model.Collect {
        // Single INSERT..RETURNING through the zent driver; sql_scan maps the
        // aliased columns onto model.Collect by name (UUID pk is generated
        // by the table default, so the write-back comes from RETURNING).
        if (zent_db.getDriver()) |drv| {
            return (try zent.sql_scan.queryOne(
                model.Collect,
                self.allocator,
                drv,
                "INSERT INTO collects (user_id, collect_type, content, uuid) VALUES ($1, $2, $3, $4) RETURNING id::text AS id, user_id, collect_type, content, uuid, EXTRACT(EPOCH FROM create_time)::bigint AS create_time",
                &.{ .{ .string = user_id }, .{ .string = collect_type }, .{ .string = content }, .{ .string = uuid } },
            )) orelse error.InsertFailed;
        }
        const sql = "INSERT INTO collects (user_id, collect_type, content, uuid) VALUES ($1, $2, $3, $4) RETURNING id::text, user_id, collect_type, content, uuid, EXTRACT(EPOCH FROM create_time)::bigint";
        const params = &[_]db_mod.QueryParam{ .{ .string = user_id }, .{ .string = collect_type }, .{ .string = content }, .{ .string = uuid } };
        const result = try self.db.queryParams(sql, params);
        defer freeResult(self.allocator, result);
        if (result.row_count == 0) return error.InsertFailed;
        const row = result.rows[0];
        return model.Collect{
            .id = try self.allocator.dupe(u8, row[0]),
            .user_id = try self.allocator.dupe(u8, row[1]),
            .collect_type = try self.allocator.dupe(u8, row[2]),
            .content = try self.allocator.dupe(u8, row[3]),
            .uuid = try self.allocator.dupe(u8, row[4]),
            .create_time = std.fmt.parseInt(i64, row[5], 10) catch 0,
        };
    }

    pub fn removeCollect(self: *CollectStore, user_id: []const u8, collect_ids: []const []const u8) !bool {
        if (zent_db.getClient()) |client| {
            const preds = client.collect.predicates;
            for (collect_ids) |cid| {
                // Deleting someone else's row deletes 0; a DB failure must not
                // be reported as a successful removal.
                _ = try zent.crud_helpers.delete(client.collect, .{ preds.idEQ(.{ .string = cid }), preds.user_idEQ(.{ .string = user_id }) });
            }
            return true;
        }
        for (collect_ids) |cid| {
            const sql = "DELETE FROM collects WHERE id = $1 AND user_id = $2";
            const params = &[_]db_mod.QueryParam{ .{ .string = cid }, .{ .string = user_id } };
            _ = try self.db.execParams(sql, params);
        }
        return true;
    }

    pub fn getCollects(self: *CollectStore, allocator: std.mem.Allocator, user_id: []const u8, collect_types: []const []const u8, page: u32, size: u32) ![]model.Collect {
        const offset = (if (page > 0) page - 1 else 0) * size;

        if (zent_db.getDriver()) |drv| {
            var sql_buf = std.ArrayList(u8).empty;
            defer sql_buf.deinit(self.allocator);
            var args = std.ArrayList(zent.sql.Value).empty;
            defer args.deinit(self.allocator);
            try sql_buf.appendSlice(self.allocator, "SELECT id::text AS id, user_id, collect_type, content, uuid, EXTRACT(EPOCH FROM create_time)::bigint AS create_time FROM collects WHERE user_id = $1");
            try args.append(self.allocator, .{ .string = user_id });
            if (collect_types.len > 0) {
                try sql_buf.appendSlice(self.allocator, " AND collect_type IN (");
                for (collect_types, 0..) |t, i| {
                    if (i > 0) try sql_buf.append(self.allocator, ',');
                    try args.append(self.allocator, .{ .string = t });
                    try sql_buf.print(self.allocator, "${d}", .{args.items.len});
                }
                try sql_buf.append(self.allocator, ')');
            }
            try sql_buf.print(self.allocator, " ORDER BY create_time DESC LIMIT ${d} OFFSET ${d}", .{ args.items.len + 1, args.items.len + 2 });
            try args.append(self.allocator, .{ .int = @intCast(size) });
            try args.append(self.allocator, .{ .int = @intCast(offset) });

            var rows = try zent.sql_scan.queryAll(model.Collect, allocator, drv, sql_buf.items, args.items);
            // Strings were duplicated by the scanner into `allocator`; the
            // list buffer shrinks to the returned slice.
            return rows.toOwnedSlice();
        }

        var sql: []const u8 = undefined;
        var type_filter: []const u8 = "";
        var params_list = std.ArrayList(db_mod.QueryParam).empty;
        defer params_list.deinit(self.allocator);
        try params_list.append(self.allocator, .{ .string = user_id });

        if (collect_types.len > 0) {
            var type_builder = std.ArrayList(u8).empty;
            defer type_builder.deinit(self.allocator);
            for (collect_types, 0..) |t, i| {
                try params_list.append(self.allocator, .{ .string = t });
                if (i > 0) try type_builder.appendSlice(self.allocator, ", ");
                var idx_buf: [16]u8 = undefined;
                const idx_str = try std.fmt.bufPrint(&idx_buf, "${d}", .{params_list.items.len});
                try type_builder.appendSlice(self.allocator, idx_str);
            }
            const inner = try type_builder.toOwnedSlice(self.allocator);
            defer self.allocator.free(inner);
            type_filter = try std.fmt.allocPrint(self.allocator, " AND collect_type IN ({s})", .{inner});
        }
        defer if (type_filter.len > 0) self.allocator.free(type_filter);

        sql = try std.fmt.allocPrint(self.allocator, "SELECT id::text, user_id, collect_type, content, uuid, EXTRACT(EPOCH FROM create_time)::bigint FROM collects WHERE user_id = $1{s} ORDER BY create_time DESC LIMIT ${d} OFFSET ${d}", .{ type_filter, params_list.items.len + 1, params_list.items.len + 2 });
        defer self.allocator.free(sql);
        try params_list.append(self.allocator, .{ .int = size });
        try params_list.append(self.allocator, .{ .int = offset });

        const result = self.db.queryParams(sql, params_list.items) catch return &[_]model.Collect{};
        defer freeResult(self.allocator, result);

        var list = std.ArrayList(model.Collect).empty;
        for (result.rows) |row| {
            try list.append(allocator, model.Collect{
                .id = try allocator.dupe(u8, row[0]),
                .user_id = try allocator.dupe(u8, row[1]),
                .collect_type = try allocator.dupe(u8, row[2]),
                .content = try allocator.dupe(u8, row[3]),
                .uuid = try allocator.dupe(u8, row[4]),
                .create_time = std.fmt.parseInt(i64, row[5], 10) catch 0,
            });
        }
        return list.toOwnedSlice(allocator);
    }
};
