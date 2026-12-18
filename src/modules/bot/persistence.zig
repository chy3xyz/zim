//! Bot agent persistence (Phase 121) — PostgreSQL via the zent driver.
//!
//! One `bot_agents` row per agent; the matching `users` row (robot account,
//! app_manager_level = 2) is managed by the gateway handlers through
//! user_mod so profiles stay in sync with the IM user table.

const std = @import("std");
const core = @import("core");
const zent = @import("zent");
const zent_db = @import("../../zent_db.zig");

pub const Agent = struct {
    user_id: []const u8,
    nickname: []const u8,
    face_url: []const u8,
    url: []const u8,
    api_key: []const u8,
    identity: []const u8,
    model: []const u8,
    prompts: []const u8,
    create_time: i64,
};

pub const AgentCreateInput = struct {
    user_id: []const u8,
    nickname: []const u8,
    face_url: []const u8,
    url: []const u8,
    api_key: []const u8,
    identity: []const u8,
    model: []const u8,
    prompts: []const u8,
};

pub const AgentUpdateInput = struct {
    nickname: ?[]const u8 = null,
    face_url: ?[]const u8 = null,
    url: ?[]const u8 = null,
    api_key: ?[]const u8 = null,
    identity: ?[]const u8 = null,
    model: ?[]const u8 = null,
    prompts: ?[]const u8 = null,
};

const agent_columns =
    "user_id, nickname, face_url, url, api_key, identity, model, prompts, " ++
    "EXTRACT(EPOCH FROM create_time)::bigint AS create_time";

/// Fetch one agent (strings owned by `allocator`; pass an arena for
/// short-lived worker/test callers).
pub fn getAgent(allocator: std.mem.Allocator, user_id: []const u8) !?Agent {
    const drv = zent_db.getDriver() orelse return error.DbNotInitialized;
    const row = (try zent.sql_scan.queryOne(
        Agent,
        allocator,
        drv,
        "SELECT " ++ agent_columns ++ " FROM bot_agents WHERE user_id = $1",
        &.{.{ .string = user_id }},
    )) orelse return null;
    return row;
}

pub fn agentExists(user_id: []const u8) bool {
    const drv = zent_db.getDriver() orelse return false;
    const row = (zent.sql_scan.queryOne(
        struct { user_id: []const u8 },
        core.getAllocator(),
        drv,
        "SELECT user_id FROM bot_agents WHERE user_id = $1 LIMIT 1",
        &.{.{ .string = user_id }},
    ) catch return false) orelse return false;
    return row.user_id.len > 0;
}

pub fn createAgent(input: AgentCreateInput) !void {
    const drv = zent_db.getDriver() orelse return error.DbNotInitialized;
    _ = try drv.exec(
        "INSERT INTO bot_agents (user_id, nickname, face_url, url, api_key, identity, model, prompts, create_time, updated_at) " ++
            "VALUES ($1, $2, $3, $4, $5, $6, $7, $8, NOW(), NOW())",
        &.{
            .{ .string = input.user_id },
            .{ .string = input.nickname },
            .{ .string = input.face_url },
            .{ .string = input.url },
            .{ .string = input.api_key },
            .{ .string = input.identity },
            .{ .string = input.model },
            .{ .string = input.prompts },
        },
    );
}

/// Read-merge-write partial update; false when the agent does not exist.
pub fn updateAgent(user_id: []const u8, input: AgentUpdateInput) !bool {
    const drv = zent_db.getDriver() orelse return error.DbNotInitialized;
    const allocator = core.getAllocator();
    const current = (try zent.sql_scan.queryOne(
        Agent,
        allocator,
        drv,
        "SELECT " ++ agent_columns ++ " FROM bot_agents WHERE user_id = $1",
        &.{.{ .string = user_id }},
    )) orelse return false;
    const res = try drv.exec(
        "UPDATE bot_agents SET nickname = $2, face_url = $3, url = $4, api_key = $5, identity = $6, model = $7, prompts = $8, updated_at = NOW() " ++
            "WHERE user_id = $1",
        &.{
            .{ .string = user_id },
            .{ .string = input.nickname orelse current.nickname },
            .{ .string = input.face_url orelse current.face_url },
            .{ .string = input.url orelse current.url },
            .{ .string = input.api_key orelse current.api_key },
            .{ .string = input.identity orelse current.identity },
            .{ .string = input.model orelse current.model },
            .{ .string = input.prompts orelse current.prompts },
        },
    );
    return res.rows_affected > 0;
}

pub fn deleteAgents(user_ids: []const []const u8) !void {
    const drv = zent_db.getDriver() orelse return error.DbNotInitialized;
    for (user_ids) |uid| {
        _ = try drv.exec("DELETE FROM bot_agents WHERE user_id = $1", &.{.{ .string = uid }});
    }
}

fn buildFilter(allocator: std.mem.Allocator, filter: []const []const u8) ![]const u8 {
    if (filter.len == 0) return "";
    var sql: std.ArrayList(u8) = .empty;
    errdefer sql.deinit(allocator);
    try sql.appendSlice(allocator, " WHERE user_id IN (");
    for (filter, 0..) |_, i| {
        if (i > 0) try sql.appendSlice(allocator, ", ");
        var buf: [16]u8 = undefined;
        try sql.appendSlice(allocator, try std.fmt.bufPrint(&buf, "${d}", .{i + 1}));
    }
    try sql.appendSlice(allocator, ")");
    return try sql.toOwnedSlice(allocator);
}

fn filterParams(allocator: std.mem.Allocator, filter: []const []const u8) ![]zent.sql.Value {
    var params = try allocator.alloc(zent.sql.Value, filter.len);
    for (filter, 0..) |uid, i| params[i] = .{ .string = uid };
    return params;
}

pub fn listAgents(allocator: std.mem.Allocator, filter: []const []const u8, offset: i64, limit: i64) ![]Agent {
    const drv = zent_db.getDriver() orelse return error.DbNotInitialized;
    const where = try buildFilter(allocator, filter);
    defer if (where.len > 0) allocator.free(where);
    const sql = try std.fmt.allocPrint(
        allocator,
        "SELECT " ++ agent_columns ++ " FROM bot_agents{s} ORDER BY create_time DESC, user_id ASC LIMIT ${d} OFFSET ${d}",
        .{ where, filter.len + 1, filter.len + 2 },
    );
    defer allocator.free(sql);
    var params = try allocator.alloc(zent.sql.Value, filter.len + 2);
    defer allocator.free(params);
    for (filter, 0..) |uid, i| params[i] = .{ .string = uid };
    params[filter.len] = .{ .int = limit };
    params[filter.len + 1] = .{ .int = offset };
    var rows = try zent.sql_scan.queryAll(Agent, allocator, drv, sql, params);
    return rows.toOwnedSlice();
}

pub fn countAgents(allocator: std.mem.Allocator, filter: []const []const u8) i64 {
    const drv = zent_db.getDriver() orelse return 0;
    const where = buildFilter(allocator, filter) catch return 0;
    defer if (where.len > 0) allocator.free(where);
    const sql = std.fmt.allocPrint(allocator, "SELECT COUNT(*) AS total FROM bot_agents{s}", .{where}) catch return 0;
    defer allocator.free(sql);
    const params = filterParams(allocator, filter) catch return 0;
    defer allocator.free(params);
    const row = (zent.sql_scan.queryOne(
        struct { total: i64 },
        allocator,
        drv,
        sql,
        params,
    ) catch return 0) orelse return 0;
    return row.total;
}
