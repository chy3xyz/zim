//! Admin persistence (Phase 89) — Go open-im-chat aligned admin surface.
//!
//! - `admin_blocks`: banned users (login rejected, sessions force-logged out)
//! - `client_configs.allow_register`: registration toggle ("1"/"0"; absent = allowed)
//! - `app_versions`: mobile/desktop release metadata (admin panel)
//! - `default_users` / `default_groups`: onboarding defaults (admin panel)
//! - `notification_accounts`: system-notification sender profiles
//!
//! Dual-path zent (docs/zent-migration.md): PK deletes + toggles are single
//! statements via `drv.exec`; reads/list scan via `sql_scan` DTOs.

const std = @import("std");
const core = @import("core");
const zent = @import("zent");
const zent_db = @import("../../zent_db.zig");

pub const BlockInfo = struct {
    user_id: []const u8,
    reason: []const u8,
    operator_user_id: []const u8,
    create_time: i64,
};

/// Joined view for the admin panel: block row + live profile fields
/// (BlockUserInfo camelCase contract is applied by the handler DTO).
pub const BlockUserRow = struct {
    user_id: []const u8,
    reason: []const u8,
    operator_user_id: []const u8,
    create_time: i64,
    nickname: []const u8,
    face_url: []const u8,
    gender: i64,
};

pub fn isBlocked(user_id: []const u8) bool {
    const drv = zent_db.getDriver() orelse return false;
    const row = (zent.sql_scan.queryOne(
        struct { user_id: []const u8 },
        core.getAllocator(),
        drv,
        "SELECT user_id FROM admin_blocks WHERE user_id = $1",
        &.{.{ .string = user_id }},
    ) catch return false) orelse return false;
    return row.user_id.len > 0;
}

pub fn blockUser(user_id: []const u8, reason: []const u8, operator_user_id: []const u8) !void {
    const drv = zent_db.getDriver() orelse return error.DbNotInitialized;
    _ = try drv.exec(
        "INSERT INTO admin_blocks (user_id, reason, operator_user_id, create_time) VALUES ($1, $2, $3, $4) ON CONFLICT (user_id) DO UPDATE SET reason = EXCLUDED.reason, operator_user_id = EXCLUDED.operator_user_id",
        &.{ .{ .string = user_id }, .{ .string = reason }, .{ .string = operator_user_id }, .{ .int = core.unixNowSeconds() } },
    );
}

pub fn unblockUser(user_id: []const u8) !void {
    const drv = zent_db.getDriver() orelse return error.DbNotInitialized;
    _ = try drv.exec("DELETE FROM admin_blocks WHERE user_id = $1", &.{.{ .string = user_id }});
}

/// Newest-first blocked list joined with user profiles, paginated.
pub fn searchBlocks(allocator: std.mem.Allocator, offset: i64, limit: i64) ![]BlockUserRow {
    const drv = zent_db.getDriver() orelse return error.DbNotInitialized;
    var rows = try zent.sql_scan.queryAll(
        BlockUserRow,
        allocator,
        drv,
        "SELECT b.user_id, b.reason, b.operator_user_id, b.create_time, COALESCE(u.nickname, '') AS nickname, COALESCE(u.face_url, '') AS face_url, COALESCE(u.gender, 0) AS gender " ++
            "FROM admin_blocks b LEFT JOIN users u ON b.user_id = u.user_id ORDER BY b.create_time DESC LIMIT $1 OFFSET $2",
        &.{ .{ .int = limit }, .{ .int = offset } },
    );
    return rows.toOwnedSlice();
}

pub fn countBlocks() i64 {
    const drv = zent_db.getDriver() orelse return 0;
    const row = (zent.sql_scan.queryOne(
        struct { total: i64 },
        core.getAllocator(),
        drv,
        "SELECT COUNT(*) AS total FROM admin_blocks",
        &.{},
    ) catch return 0) orelse return 0;
    return row.total;
}

/// Registration toggle stored in client_configs (key absent = allowed).
pub fn getAllowRegister() bool {
    const drv = zent_db.getDriver() orelse return true;
    const row = (zent.sql_scan.queryOne(
        struct { value: []const u8 },
        core.getAllocator(),
        drv,
        "SELECT value FROM client_configs WHERE key = 'allow_register'",
        &.{},
    ) catch return true) orelse return true;
    return !std.mem.eql(u8, row.value, "0");
}

pub fn setAllowRegister(enabled: bool) !void {
    const drv = zent_db.getDriver() orelse return error.DbNotInitialized;
    _ = try drv.exec(
        "INSERT INTO client_configs (key, value, update_time) VALUES ($1, $2, NOW()) " ++
            "ON CONFLICT (key) DO UPDATE SET value = EXCLUDED.value, update_time = NOW()",
        &.{ .{ .string = "allow_register" }, .{ .string = if (enabled) "1" else "0" } },
    );
}

/// True when a users row exists for `user_id`.
pub fn userExists(user_id: []const u8) bool {
    const drv = zent_db.getDriver() orelse return false;
    const row = (zent.sql_scan.queryOne(
        struct { user_id: []const u8 },
        core.getAllocator(),
        drv,
        "SELECT user_id FROM users WHERE user_id = $1",
        &.{.{ .string = user_id }},
    ) catch return false) orelse return false;
    return row.user_id.len > 0;
}

/// Idempotent admin seed: INSERT if missing, then promote to
/// app_manager_level = 1 (covers a pre-existing normal account of the same id).
pub fn ensureAdminUser(user_id: []const u8, password_hash: []const u8) !void {
    const drv = zent_db.getDriver() orelse return error.DbNotInitialized;
    _ = try drv.exec(
        "INSERT INTO users (user_id, nickname, face_url, gender, level, birth, area_code, telephone, ex, app_manager_level, global_recv_msg_opt, register_type, password_hash, create_time) " ++
            "VALUES ($1, 'Administrator', '', 1, 1, NULL, '', '', '', 1, 0, 0, $2, NOW()) ON CONFLICT (user_id) DO NOTHING",
        &.{ .{ .string = user_id }, .{ .string = password_hash } },
    );
    _ = try drv.exec(
        "UPDATE users SET app_manager_level = 1, password_hash = $2 WHERE user_id = $1",
        &.{ .{ .string = user_id }, .{ .string = password_hash } },
    );
}

// ============================================================
// App release versions (/application/*)
// ============================================================

pub const AppVersion = struct {
    id: []const u8,
    platform: []const u8,
    version_str: []const u8,
    url: []const u8,
    description: []const u8,
    is_force: bool,
    is_latest: bool,
    is_hot: bool,
    create_time: i64,
};

fn joinPlatforms(allocator: std.mem.Allocator, platforms: []const []const u8) ![]const u8 {
    var out = std.ArrayList(u8).empty;
    errdefer out.deinit(allocator);
    for (platforms, 0..) |p, i| {
        if (i > 0) try out.append(allocator, ',');
        try out.appendSlice(allocator, p);
    }
    return out.toOwnedSlice(allocator);
}

/// Insert a release row and return its generated id. `latest` is exclusive per
/// platform: enabling it clears the previous latest marker first.
pub fn addAppVersion(
    platform: []const u8,
    version: []const u8,
    url: []const u8,
    description: []const u8,
    is_force: bool,
    is_latest: bool,
    is_hot: bool,
) ![]const u8 {
    const drv = zent_db.getDriver() orelse return error.DbNotInitialized;
    _ = try drv.exec(
        "UPDATE app_versions SET is_latest = FALSE WHERE platform = $1 AND $2::boolean",
        &.{ .{ .string = platform }, .{ .bool = is_latest } },
    );
    const row = (try zent.sql_scan.queryOne(
        struct { id: []const u8 },
        core.getAllocator(),
        drv,
        "INSERT INTO app_versions (platform, version, url, description, is_force, is_latest, is_hot) " ++
            "VALUES ($1, $2, $3, $4, $5, $6, $7) RETURNING id",
        &.{
            .{ .string = platform },
            .{ .string = version },
            .{ .string = url },
            .{ .string = description },
            .{ .bool = is_force },
            .{ .bool = is_latest },
            .{ .bool = is_hot },
        },
    )) orelse return error.DatabaseError;
    return row.id;
}

/// Replace every editable field of a release row. Returns false when the id
/// does not exist.
pub fn updateAppVersion(
    id: []const u8,
    platform: []const u8,
    version: []const u8,
    url: []const u8,
    description: []const u8,
    is_force: bool,
    is_latest: bool,
    is_hot: bool,
) !bool {
    const drv = zent_db.getDriver() orelse return error.DbNotInitialized;
    _ = try drv.exec(
        "UPDATE app_versions SET is_latest = FALSE WHERE platform = $1 AND id <> $2 AND $3::boolean",
        &.{ .{ .string = platform }, .{ .string = id }, .{ .bool = is_latest } },
    );
    const res = try drv.exec(
        "UPDATE app_versions SET platform = $2, version = $3, url = $4, description = $5, is_force = $6, is_latest = $7, is_hot = $8 WHERE id = $1",
        &.{
            .{ .string = id },
            .{ .string = platform },
            .{ .string = version },
            .{ .string = url },
            .{ .string = description },
            .{ .bool = is_force },
            .{ .bool = is_latest },
            .{ .bool = is_hot },
        },
    );
    return res.rows_affected > 0;
}

pub fn deleteAppVersions(ids: []const []const u8) !void {
    const drv = zent_db.getDriver() orelse return error.DbNotInitialized;
    const csv = try joinCSV(core.getAllocator(), ids);
    defer core.getAllocator().free(csv);
    _ = try drv.exec(
        "DELETE FROM app_versions WHERE id = ANY(string_to_array($1::text, $2::text))",
        &.{ .{ .string = csv }, .{ .string = "," } },
    );
}

pub fn listAppVersions(
    allocator: std.mem.Allocator,
    platforms: []const []const u8,
    offset: i64,
    limit: i64,
) ![]AppVersion {
    const drv = zent_db.getDriver() orelse return error.DbNotInitialized;
    const csv = try joinPlatforms(allocator, platforms);
    defer allocator.free(csv);
    var rows = try zent.sql_scan.queryAll(
        AppVersion,
        allocator,
        drv,
        "SELECT id, platform, version AS version_str, url, description, is_force, is_latest, is_hot, " ++
            "EXTRACT(EPOCH FROM create_time)::bigint AS create_time FROM app_versions " ++
            "WHERE ($1::text = $2::text OR platform = ANY(string_to_array($1::text, $3::text))) " ++
            "ORDER BY create_time DESC LIMIT $4 OFFSET $5",
        &.{ .{ .string = csv }, .{ .string = "" }, .{ .string = "," }, .{ .int = limit }, .{ .int = offset } },
    );
    return rows.toOwnedSlice();
}

pub fn countAppVersions(platforms: []const []const u8) i64 {
    const drv = zent_db.getDriver() orelse return 0;
    const allocator = core.getAllocator();
    const csv = joinPlatforms(allocator, platforms) catch return 0;
    defer allocator.free(csv);
    const row = (zent.sql_scan.queryOne(
        struct { total: i64 },
        allocator,
        drv,
        "SELECT COUNT(*) AS total FROM app_versions " ++
            "WHERE ($1::text = $2::text OR platform = ANY(string_to_array($1::text, $3::text)))",
        &.{ .{ .string = csv }, .{ .string = "" }, .{ .string = "," } },
    ) catch return 0) orelse return 0;
    return row.total;
}

// ============================================================
// Default friends / groups (/default/*)
// ============================================================

pub const DefaultEntry = struct {
    id: []const u8,
    create_time: i64,
};

fn joinCSV(allocator: std.mem.Allocator, values: []const []const u8) ![]const u8 {
    var out = std.ArrayList(u8).empty;
    errdefer out.deinit(allocator);
    for (values, 0..) |v, i| {
        if (i > 0) try out.append(allocator, ',');
        try out.appendSlice(allocator, v);
    }
    return out.toOwnedSlice(allocator);
}

fn addDefaultEntries(table: []const u8, column: []const u8, ids: []const []const u8) !void {
    const drv = zent_db.getDriver() orelse return error.DbNotInitialized;
    const allocator = core.getAllocator();
    const sql = try std.fmt.allocPrint(allocator, "INSERT INTO {s} ({s}) VALUES ($1) ON CONFLICT ({s}) DO NOTHING", .{ table, column, column });
    defer allocator.free(sql);
    for (ids) |id| {
        _ = try drv.exec(sql, &.{.{ .string = id }});
    }
}

fn removeDefaultEntries(table: []const u8, column: []const u8, ids: []const []const u8) !void {
    const drv = zent_db.getDriver() orelse return error.DbNotInitialized;
    const allocator = core.getAllocator();
    const sql = try std.fmt.allocPrint(allocator, "DELETE FROM {s} WHERE {s} = $1", .{ table, column });
    defer allocator.free(sql);
    for (ids) |id| {
        _ = try drv.exec(sql, &.{.{ .string = id }});
    }
}

fn listDefaultEntries(table: []const u8, column: []const u8, allocator: std.mem.Allocator, keyword: []const u8, offset: i64, limit: i64) ![]DefaultEntry {
    const drv = zent_db.getDriver() orelse return error.DbNotInitialized;
    const pattern = try std.fmt.allocPrint(allocator, "%{s}%", .{keyword});
    defer allocator.free(pattern);
    const sql = try std.fmt.allocPrint(allocator, "SELECT {s} AS id, EXTRACT(EPOCH FROM create_time)::bigint AS create_time FROM {s} " ++
        "WHERE ($1::text = $2::text OR {s} ILIKE $3::text) " ++
        "ORDER BY create_time DESC LIMIT $4 OFFSET $5", .{ column, table, column });
    defer allocator.free(sql);
    var rows = try zent.sql_scan.queryAll(DefaultEntry, allocator, drv, sql, &.{
        .{ .string = keyword },
        .{ .string = "" },
        .{ .string = pattern },
        .{ .int = limit },
        .{ .int = offset },
    });
    return rows.toOwnedSlice();
}

fn countDefaultEntries(table: []const u8, column: []const u8, keyword: []const u8) i64 {
    const drv = zent_db.getDriver() orelse return 0;
    const allocator = core.getAllocator();
    const pattern = std.fmt.allocPrint(allocator, "%{s}%", .{keyword}) catch return 0;
    defer allocator.free(pattern);
    const sql = std.fmt.allocPrint(allocator, "SELECT COUNT(*) AS total FROM {s} WHERE ($1::text = $2::text OR {s} ILIKE $3::text)", .{ table, column }) catch return 0;
    defer allocator.free(sql);
    const row = (zent.sql_scan.queryOne(struct { total: i64 }, allocator, drv, sql, &.{
        .{ .string = keyword },
        .{ .string = "" },
        .{ .string = pattern },
    }) catch return 0) orelse return 0;
    return row.total;
}

pub fn addDefaultUsers(user_ids: []const []const u8) !void {
    return addDefaultEntries("default_users", "user_id", user_ids);
}

pub fn removeDefaultUsers(user_ids: []const []const u8) !void {
    return removeDefaultEntries("default_users", "user_id", user_ids);
}

pub fn listDefaultUsers(allocator: std.mem.Allocator, keyword: []const u8, offset: i64, limit: i64) ![]DefaultEntry {
    return listDefaultEntries("default_users", "user_id", allocator, keyword, offset, limit);
}

pub fn countDefaultUsers(keyword: []const u8) i64 {
    return countDefaultEntries("default_users", "user_id", keyword);
}

pub fn addDefaultGroups(group_ids: []const []const u8) !void {
    return addDefaultEntries("default_groups", "group_id", group_ids);
}

pub fn removeDefaultGroups(group_ids: []const []const u8) !void {
    return removeDefaultEntries("default_groups", "group_id", group_ids);
}

pub fn listDefaultGroups(allocator: std.mem.Allocator, keyword: []const u8, offset: i64, limit: i64) ![]DefaultEntry {
    return listDefaultEntries("default_groups", "group_id", allocator, keyword, offset, limit);
}

pub fn countDefaultGroups(keyword: []const u8) i64 {
    return countDefaultEntries("default_groups", "group_id", keyword);
}

// ============================================================
// Notification accounts (/user/*_notification_account)
// ============================================================

pub const NotificationAccount = struct {
    user_id: []const u8,
    nickname: []const u8,
    face_url: []const u8,
    create_time: i64,
};

pub fn addNotificationAccount(user_id: []const u8, nickname: []const u8, face_url: []const u8) !void {
    const drv = zent_db.getDriver() orelse return error.DbNotInitialized;
    _ = try drv.exec(
        "INSERT INTO notification_accounts (user_id, nickname, face_url, create_time, updated_at) " ++
            "VALUES ($1, $2, $3, NOW(), NOW()) ON CONFLICT (user_id) DO UPDATE " ++
            "SET nickname = EXCLUDED.nickname, face_url = EXCLUDED.face_url, updated_at = NOW()",
        &.{ .{ .string = user_id }, .{ .string = nickname }, .{ .string = face_url } },
    );
}

pub fn updateNotificationAccount(user_id: []const u8, nickname: ?[]const u8, face_url: ?[]const u8) !bool {
    const drv = zent_db.getDriver() orelse return error.DbNotInitialized;
    const res = try drv.exec(
        "UPDATE notification_accounts SET nickname = COALESCE($2, nickname), face_url = COALESCE($3, face_url), updated_at = NOW() WHERE user_id = $1",
        &.{
            .{ .string = user_id },
            if (nickname) |v| .{ .string = v } else .null,
            if (face_url) |v| .{ .string = v } else .null,
        },
    );
    return res.rows_affected > 0;
}

pub fn listNotificationAccounts(allocator: std.mem.Allocator, keyword: []const u8, offset: i64, limit: i64) ![]NotificationAccount {
    const drv = zent_db.getDriver() orelse return error.DbNotInitialized;
    const pattern = try std.fmt.allocPrint(allocator, "%{s}%", .{keyword});
    defer allocator.free(pattern);
    var rows = try zent.sql_scan.queryAll(
        NotificationAccount,
        allocator,
        drv,
        "SELECT user_id, nickname, face_url, EXTRACT(EPOCH FROM create_time)::bigint AS create_time FROM notification_accounts " ++
            "WHERE ($1::text = $2::text OR user_id ILIKE $3::text OR nickname ILIKE $3::text) " ++
            "ORDER BY create_time DESC LIMIT $4 OFFSET $5",
        &.{ .{ .string = keyword }, .{ .string = "" }, .{ .string = pattern }, .{ .int = limit }, .{ .int = offset } },
    );
    return rows.toOwnedSlice();
}

pub fn countNotificationAccounts(keyword: []const u8) i64 {
    const drv = zent_db.getDriver() orelse return 0;
    const allocator = core.getAllocator();
    const pattern = std.fmt.allocPrint(allocator, "%{s}%", .{keyword}) catch return 0;
    defer allocator.free(pattern);
    const row = (zent.sql_scan.queryOne(
        struct { total: i64 },
        allocator,
        drv,
        "SELECT COUNT(*) AS total FROM notification_accounts " ++
            "WHERE ($1::text = $2::text OR user_id ILIKE $3::text OR nickname ILIKE $3::text)",
        &.{ .{ .string = keyword }, .{ .string = "" }, .{ .string = pattern } },
    ) catch return 0) orelse return 0;
    return row.total;
}

// ============================================================
// App log deletion (/third/logs/delete)
// ============================================================

/// Delete log rows by numeric id or file URL. The admin UI round-trips the
/// `logID` string it received from /third/logs/search; older callers may pass
/// the upload URL directly.
pub fn deleteLogs(ids_or_urls: []const []const u8) !void {
    const drv = zent_db.getDriver() orelse return error.DbNotInitialized;
    for (ids_or_urls) |ref| {
        if (std.fmt.parseInt(i64, ref, 10)) |id| {
            _ = try drv.exec("DELETE FROM app_logs WHERE id = $1", &.{.{ .int = id }});
        } else |_| {
            _ = try drv.exec("DELETE FROM app_logs WHERE file_url = $1", &.{.{ .string = ref }});
        }
    }
}
