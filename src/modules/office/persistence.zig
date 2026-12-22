const std = @import("std");
const db_mod = @import("../db_postgres/service.zig");
const zent = @import("zent");
const zent_db = @import("../../zent_db.zig");
const model = @import("contracts/model.zig");

fn freeResult(allocator: std.mem.Allocator, result: db_mod.QueryResult) void {
    for (result.rows) |row| {
        for (row) |cell| allocator.free(cell);
        _ = allocator.free(row);
    }
    _ = allocator.free(result.rows);
}

pub const OfficePersistence = struct {
    allocator: std.mem.Allocator,
    db: *db_mod.PostgresClient,

    pub fn init(allocator: std.mem.Allocator, db: *db_mod.PostgresClient) OfficePersistence {
        return .{ .allocator = allocator, .db = db };
    }

    pub fn deinit(self: *OfficePersistence) void {
        _ = self;
    }

    pub fn getClientConfig(self: *OfficePersistence) !model.ClientConfig {
        if (zent_db.getDriver()) |drv| {
            return (zent.sql_scan.queryOne(
                model.ClientConfig,
                self.allocator,
                drv,
                "SELECT key, value, COALESCE(EXTRACT(EPOCH FROM update_time)::bigint, 0) AS update_time FROM client_configs WHERE key = 'client_config'",
                &.{},
            ) catch model.ClientConfig{
                .key = "client_config",
                .value = "{}",
                .update_time = 0,
            }) orelse model.ClientConfig{
                .key = "client_config",
                .value = "{}",
                .update_time = 0,
            };
        }
        const sql = "SELECT key, value, COALESCE(EXTRACT(EPOCH FROM update_time)::bigint, 0) FROM client_configs WHERE key = 'client_config'";
        const result = self.db.query(sql) catch return model.ClientConfig{
            .key = "client_config",
            .value = "{}",
            .update_time = 0,
        };
        defer freeResult(self.allocator, result);
        if (result.row_count == 0) return model.ClientConfig{
            .key = "client_config",
            .value = "{}",
            .update_time = 0,
        };
        const row = result.rows[0];
        return model.ClientConfig{
            .key = try self.allocator.dupe(u8, row[0]),
            .value = try self.allocator.dupe(u8, row[1]),
            .update_time = std.fmt.parseInt(i64, row[2], 10) catch 0,
        };
    }
};
