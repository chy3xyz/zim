//! Read-side of the incremental version log (migration 016).
//! Triggers maintain sync_heads/sync_changes; this module decides between an
//! incremental delta and a full refresh, mirroring OpenIM's 200-change cutoff.

const std = @import("std");
const core = @import("core");
const db_mod = @import("../db_postgres/service.zig");

pub const Change = struct {
    entity_id: []const u8,
    state: i16, // 1 insert, 2 delete, 3 update
    version: i64,
    sort_change: bool,
};

pub const Delta = struct {
    version: u64,
    version_id: []const u8,
    full: bool,
    changes: []Change,
    sort_version: u64 = 0,
    group_changed: bool = false,
};

fn freeRows(allocator: std.mem.Allocator, result: db_mod.QueryResult) void {
    for (result.rows) |row| {
        for (row) |cell| allocator.free(cell);
        _ = allocator.free(row);
    }
    _ = allocator.free(result.rows);
}

pub fn get(scope: []const u8, owner_key: []const u8, req_version: u64, req_version_id: []const u8) !Delta {
    const allocator = core.getAllocator();
    const db = db_mod.getClient();

    _ = try db.execParams(
        "INSERT INTO sync_heads(scope, owner_key, version, version_id) VALUES ($1, $2, 1, gen_random_uuid()::text) ON CONFLICT (scope, owner_key) DO NOTHING",
        &.{ .{ .string = scope }, .{ .string = owner_key } },
    );

    const head = try db.queryParams(
        "SELECT version, version_id, min_version FROM sync_heads WHERE scope = $1 AND owner_key = $2",
        &.{ .{ .string = scope }, .{ .string = owner_key } },
    );
    defer freeRows(allocator, head);
    if (head.row_count == 0) return error.SyncHeadMissing;

    const head_version = std.fmt.parseInt(u64, head.rows[0][0], 10) catch 1;
    const head_id = try allocator.dupe(u8, head.rows[0][1]);
    const min_version = std.fmt.parseInt(u64, head.rows[0][2], 10) catch 1;

    const valid_version = req_version > 0 and req_version_id.len > 0;
    const id_matches = valid_version and std.mem.eql(u8, req_version_id, head_id);
    if (!id_matches or req_version > head_version or (req_version < head_version and req_version < min_version)) {
        return .{ .version = head_version, .version_id = head_id, .full = true, .changes = &.{} };
    }
    if (req_version == head_version) {
        return .{ .version = head_version, .version_id = head_id, .full = false, .changes = &.{} };
    }

    const rows = try db.queryParams(
        "SELECT entity_id, state, version, sort_change FROM sync_changes WHERE scope = $1 AND owner_key = $2 AND version > $3 ORDER BY version ASC LIMIT 201",
        &.{ .{ .string = scope }, .{ .string = owner_key }, .{ .bigint = @intCast(req_version) } },
    );
    defer freeRows(allocator, rows);
    if (rows.row_count > 200) {
        return .{ .version = head_version, .version_id = head_id, .full = true, .changes = &.{} };
    }

    var changes = std.ArrayList(Change).empty;
    errdefer changes.deinit(allocator);
    var sort_version: u64 = 0;
    var group_changed = false;
    for (rows.rows) |row| {
        if (std.mem.eql(u8, row[0], "__group__")) {
            group_changed = true;
            continue;
        }
        const version = std.fmt.parseInt(i64, row[2], 10) catch 0;
        const sort_change = row[3].len > 0 and row[3][0] == 't';
        if (sort_change and @as(u64, @intCast(@max(version, 0))) > sort_version) {
            sort_version = @intCast(@max(version, 0));
        }
        try changes.append(allocator, .{
            .entity_id = try allocator.dupe(u8, row[0]),
            .state = std.fmt.parseInt(i16, row[1], 10) catch 3,
            .version = version,
            .sort_change = sort_change,
        });
    }
    return .{
        .version = head_version,
        .version_id = head_id,
        .full = false,
        .changes = try changes.toOwnedSlice(allocator),
        .sort_version = sort_version,
        .group_changed = group_changed,
    };
}
