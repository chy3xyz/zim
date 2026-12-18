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

pub fn removeNotificationAccount(user_id: []const u8) !void {
    const drv = zent_db.getDriver() orelse return error.DbNotInitialized;
    _ = try drv.exec("DELETE FROM notification_accounts WHERE user_id = $1", &.{.{ .string = user_id }});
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

// ============================================================
// Phase 118: open-im-chat admin parity — IP forbiddens, per-user login
// IP limits, invitation codes, applets, latest version, client-config
// KV, registration/login statistics. Enforcement hooks live in the
// account handlers (see gateway/handlers/account.zig).
// ============================================================

pub const IpForbiddenRow = struct {
    ip: []const u8,
    limit_register: bool,
    limit_login: bool,
    create_time: i64,
};

pub const IpForbiddenAdd = struct {
    ip: []const u8,
    limit_register: bool = false,
    limit_login: bool = false,
};

pub fn addIpForbiddens(items: []const IpForbiddenAdd) !void {
    const drv = zent_db.getDriver() orelse return error.DbNotInitialized;
    for (items) |it| {
        _ = try drv.exec(
            "INSERT INTO ip_forbidden (ip, limit_register, limit_login) VALUES ($1, $2, $3) " ++
                "ON CONFLICT (ip) DO UPDATE SET limit_register = EXCLUDED.limit_register, limit_login = EXCLUDED.limit_login",
            &.{ .{ .string = it.ip }, .{ .bool = it.limit_register }, .{ .bool = it.limit_login } },
        );
    }
}

pub fn deleteIpForbiddens(ips: []const []const u8) !void {
    const drv = zent_db.getDriver() orelse return error.DbNotInitialized;
    for (ips) |ip| {
        _ = try drv.exec("DELETE FROM ip_forbidden WHERE ip = $1", &.{.{ .string = ip }});
    }
}

fn ipPattern(allocator: std.mem.Allocator, keyword: []const u8) ![]u8 {
    return std.fmt.allocPrint(allocator, "%{s}%", .{keyword});
}

pub fn searchIpForbiddens(allocator: std.mem.Allocator, keyword: []const u8, status: i32, offset: i64, limit: i64) ![]IpForbiddenRow {
    const drv = zent_db.getDriver() orelse return error.DbNotInitialized;
    const pattern = try ipPattern(allocator, keyword);
    defer allocator.free(pattern);
    var rows = try zent.sql_scan.queryAll(
        IpForbiddenRow,
        allocator,
        drv,
        "SELECT ip, limit_register, limit_login, EXTRACT(EPOCH FROM create_time)::bigint AS create_time " ++
            "FROM ip_forbidden WHERE ($1::text = $2::text OR ip ILIKE $3::text) " ++
            "AND ($4::bigint = 0 OR ($4::bigint = 1 AND NOT limit_register AND NOT limit_login) " ++
            "OR ($4::bigint = 2 AND NOT limit_register AND limit_login) " ++
            "OR ($4::bigint = 3 AND limit_register AND NOT limit_login) " ++
            "OR ($4::bigint = 4 AND limit_login) OR ($4::bigint = 5 AND limit_register) " ++
            "OR ($4::bigint = 6 AND limit_register AND limit_login)) " ++
            "ORDER BY create_time DESC LIMIT $5 OFFSET $6",
        &.{ .{ .string = keyword }, .{ .string = "" }, .{ .string = pattern }, .{ .int = status }, .{ .int = limit }, .{ .int = offset } },
    );
    return rows.toOwnedSlice();
}

pub fn countIpForbiddens(keyword: []const u8, status: i32) i64 {
    const drv = zent_db.getDriver() orelse return 0;
    const allocator = core.getAllocator();
    const pattern = ipPattern(allocator, keyword) catch return 0;
    defer allocator.free(pattern);
    const row = (zent.sql_scan.queryOne(
        struct { total: i64 },
        allocator,
        drv,
        "SELECT COUNT(*) AS total FROM ip_forbidden WHERE ($1::text = $2::text OR ip ILIKE $3::text) " ++
            "AND ($4::bigint = 0 OR ($4::bigint = 1 AND NOT limit_register AND NOT limit_login) " ++
            "OR ($4::bigint = 2 AND NOT limit_register AND limit_login) " ++
            "OR ($4::bigint = 3 AND limit_register AND NOT limit_login) " ++
            "OR ($4::bigint = 4 AND limit_login) OR ($4::bigint = 5 AND limit_register) " ++
            "OR ($4::bigint = 6 AND limit_register AND limit_login))",
        &.{ .{ .string = keyword }, .{ .string = "" }, .{ .string = pattern }, .{ .int = status } },
    ) catch return 0) orelse return 0;
    return row.total;
}

pub fn getIpForbidden(ip: []const u8) ?IpForbiddenRow {
    const drv = zent_db.getDriver() orelse return null;
    const row = (zent.sql_scan.queryOne(
        IpForbiddenRow,
        core.getAllocator(),
        drv,
        "SELECT ip, limit_register, limit_login, EXTRACT(EPOCH FROM create_time)::bigint AS create_time FROM ip_forbidden WHERE ip = $1",
        &.{.{ .string = ip }},
    ) catch return null) orelse return null;
    return row;
}

pub fn isIpRegisterForbidden(ip: []const u8) bool {
    const row = getIpForbidden(ip) orelse return false;
    return row.limit_register;
}

pub fn isIpLoginForbidden(ip: []const u8) bool {
    const row = getIpForbidden(ip) orelse return false;
    return row.limit_login;
}

pub const UserIpLimitRow = struct {
    user_id: []const u8,
    ip: []const u8,
    create_time: i64,
    nickname: []const u8,
    face_url: []const u8,
};

pub const UserIpPair = struct {
    user_id: []const u8,
    ip: []const u8,
};

pub fn addUserIpLimits(items: []const UserIpPair) !void {
    const drv = zent_db.getDriver() orelse return error.DbNotInitialized;
    for (items) |it| {
        _ = try drv.exec(
            "INSERT INTO user_ip_limit_login (user_id, ip) VALUES ($1, $2) ON CONFLICT (user_id, ip) DO NOTHING",
            &.{ .{ .string = it.user_id }, .{ .string = it.ip } },
        );
    }
}

pub fn deleteUserIpLimits(items: []const UserIpPair) !void {
    const drv = zent_db.getDriver() orelse return error.DbNotInitialized;
    for (items) |it| {
        _ = try drv.exec(
            "DELETE FROM user_ip_limit_login WHERE user_id = $1 AND ip = $2",
            &.{ .{ .string = it.user_id }, .{ .string = it.ip } },
        );
    }
}

pub fn searchUserIpLimits(allocator: std.mem.Allocator, keyword: []const u8, offset: i64, limit: i64) ![]UserIpLimitRow {
    const drv = zent_db.getDriver() orelse return error.DbNotInitialized;
    const pattern = try ipPattern(allocator, keyword);
    defer allocator.free(pattern);
    var rows = try zent.sql_scan.queryAll(
        UserIpLimitRow,
        allocator,
        drv,
        "SELECT l.user_id, l.ip, EXTRACT(EPOCH FROM l.create_time)::bigint AS create_time, " ++
            "COALESCE(u.nickname, '') AS nickname, COALESCE(u.face_url, '') AS face_url " ++
            "FROM user_ip_limit_login l LEFT JOIN users u ON l.user_id = u.user_id " ++
            "WHERE ($1::text = $2::text OR l.user_id ILIKE $3::text OR l.ip ILIKE $3::text) " ++
            "ORDER BY l.create_time DESC LIMIT $4 OFFSET $5",
        &.{ .{ .string = keyword }, .{ .string = "" }, .{ .string = pattern }, .{ .int = limit }, .{ .int = offset } },
    );
    return rows.toOwnedSlice();
}

pub fn countUserIpLimits(keyword: []const u8) i64 {
    const drv = zent_db.getDriver() orelse return 0;
    const allocator = core.getAllocator();
    const pattern = ipPattern(allocator, keyword) catch return 0;
    defer allocator.free(pattern);
    const row = (zent.sql_scan.queryOne(
        struct { total: i64 },
        allocator,
        drv,
        "SELECT COUNT(*) AS total FROM user_ip_limit_login WHERE ($1::text = $2::text OR user_id ILIKE $3::text OR ip ILIKE $3::text)",
        &.{ .{ .string = keyword }, .{ .string = "" }, .{ .string = pattern } },
    ) catch return 0) orelse return 0;
    return row.total;
}

/// Allowlist semantics (Go CheckLoginForbidden): once a user has any
/// limit rows, only (user, ip) pairs present in the table may log in.
pub fn isUserIpLimited(user_id: []const u8, ip: []const u8) bool {
    const drv = zent_db.getDriver() orelse return false;
    const allocator = core.getAllocator();
    const present = (zent.sql_scan.queryOne(
        struct { user_id: []const u8 },
        allocator,
        drv,
        "SELECT user_id FROM user_ip_limit_login WHERE user_id = $1 AND ip = $2",
        &.{ .{ .string = user_id }, .{ .string = ip } },
    ) catch return false) != null;
    if (present) return false;
    const any = (zent.sql_scan.queryOne(
        struct { total: i64 },
        allocator,
        drv,
        "SELECT COUNT(*) AS total FROM user_ip_limit_login WHERE user_id = $1",
        &.{.{ .string = user_id }},
    ) catch return false) orelse return false;
    return any.total > 0;
}

pub const InvitationRow = struct {
    code: []const u8,
    used_user_id: []const u8,
    create_time: i64,
    used_nickname: []const u8,
    used_face_url: []const u8,
};

pub fn addInvitationCodes(codes: []const []const u8) !void {
    const drv = zent_db.getDriver() orelse return error.DbNotInitialized;
    if (codes.len == 0) return error.InvitationCodeExists;
    for (codes) |code| {
        const existing = (zent.sql_scan.queryOne(
            struct { code: []const u8 },
            core.getAllocator(),
            drv,
            "SELECT code FROM invitation_codes WHERE code = $1",
            &.{.{ .string = code }},
        ) catch return error.DbNotInitialized) != null;
        if (existing) return error.InvitationCodeExists;
    }
    for (codes) |code| {
        _ = try drv.exec(
            "INSERT INTO invitation_codes (code) VALUES ($1)",
            &.{.{ .string = code }},
        );
    }
}

/// Generate `num` codes of `len` chars from `chars` (Go default charset
/// when empty) and insert them. Returns the codes actually inserted
/// (collisions are skipped silently — generation is best-effort volume).
pub fn genInvitationCodes(allocator: std.mem.Allocator, len: usize, num: usize, chars: []const u8) ![][]const u8 {
    const drv = zent_db.getDriver() orelse return error.DbNotInitialized;
    const charset = if (chars.len > 0) chars else "0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ";
    var out = std.ArrayList([]const u8).empty;
    errdefer {
        for (out.items) |c| allocator.free(c);
        out.deinit(allocator);
    }
    var buf: [128]u8 = undefined;
    if (len == 0 or len > buf.len) return error.InvitationCodeExists;
    var i: usize = 0;
    while (i < num) : (i += 1) {
        var rnd: [128]u8 = undefined;
        core.secureRandomBytes(rnd[0..len]);
        for (0..len) |j| buf[j] = charset[rnd[j] % charset.len];
        const code = try allocator.dupe(u8, buf[0..len]);
        errdefer allocator.free(code);
        const inserted = (zent.sql_scan.queryOne(
            struct { code: []const u8 },
            allocator,
            drv,
            "INSERT INTO invitation_codes (code) VALUES ($1) ON CONFLICT (code) DO NOTHING RETURNING code",
            &.{.{ .string = code }},
        ) catch return error.DbNotInitialized) != null;
        if (inserted) {
            try out.append(allocator, code);
        } else {
            allocator.free(code);
        }
    }
    return out.toOwnedSlice(allocator);
}

pub fn deleteInvitationCodes(codes: []const []const u8) !void {
    const drv = zent_db.getDriver() orelse return error.DbNotInitialized;
    for (codes) |code| {
        _ = try drv.exec("DELETE FROM invitation_codes WHERE code = $1", &.{.{ .string = code }});
    }
}

pub fn searchInvitationCodes(allocator: std.mem.Allocator, keyword: []const u8, status: i32, offset: i64, limit: i64) ![]InvitationRow {
    const drv = zent_db.getDriver() orelse return error.DbNotInitialized;
    const pattern = try ipPattern(allocator, keyword);
    defer allocator.free(pattern);
    var rows = try zent.sql_scan.queryAll(
        InvitationRow,
        allocator,
        drv,
        "SELECT c.code, c.used_user_id, EXTRACT(EPOCH FROM c.create_time)::bigint AS create_time, " ++
            "COALESCE(u.nickname, '') AS used_nickname, COALESCE(u.face_url, '') AS used_face_url " ++
            "FROM invitation_codes c LEFT JOIN users u ON c.used_user_id = u.user_id " ++
            "WHERE ($1::text = $2::text OR c.code ILIKE $3::text OR c.used_user_id ILIKE $3::text) " ++
            "AND ($4::bigint = 0 OR ($4::bigint = 1 AND c.used_user_id <> '') OR ($4::bigint = 2 AND c.used_user_id = '')) " ++
            "ORDER BY c.create_time DESC LIMIT $5 OFFSET $6",
        &.{ .{ .string = keyword }, .{ .string = "" }, .{ .string = pattern }, .{ .int = status }, .{ .int = limit }, .{ .int = offset } },
    );
    return rows.toOwnedSlice();
}

pub fn countInvitationCodes(keyword: []const u8, status: i32) i64 {
    const drv = zent_db.getDriver() orelse return 0;
    const allocator = core.getAllocator();
    const pattern = ipPattern(allocator, keyword) catch return 0;
    defer allocator.free(pattern);
    const row = (zent.sql_scan.queryOne(
        struct { total: i64 },
        allocator,
        drv,
        "SELECT COUNT(*) AS total FROM invitation_codes " ++
            "WHERE ($1::text = $2::text OR code ILIKE $3::text OR used_user_id ILIKE $3::text) " ++
            "AND ($4::bigint = 0 OR ($4::bigint = 1 AND used_user_id <> '') OR ($4::bigint = 2 AND used_user_id = ''))",
        &.{ .{ .string = keyword }, .{ .string = "" }, .{ .string = pattern }, .{ .int = status } },
    ) catch return 0) orelse return 0;
    return row.total;
}

/// True when the code exists and has not been consumed yet.
pub fn checkInvitationCodeUsable(code: []const u8) bool {
    const drv = zent_db.getDriver() orelse return false;
    const row = (zent.sql_scan.queryOne(
        struct { used_user_id: []const u8 },
        core.getAllocator(),
        drv,
        "SELECT used_user_id FROM invitation_codes WHERE code = $1",
        &.{.{ .string = code }},
    ) catch return false) orelse return false;
    return row.used_user_id.len == 0;
}

/// Atomically consume an unused code for `user_id` (false when the code
/// is unknown or already used — concurrent registers cannot double-spend).
pub fn useInvitationCode(code: []const u8, user_id: []const u8) bool {
    const drv = zent_db.getDriver() orelse return false;
    const row = (zent.sql_scan.queryOne(
        struct { code: []const u8 },
        core.getAllocator(),
        drv,
        "UPDATE invitation_codes SET used_user_id = $2 WHERE code = $1 AND used_user_id = '' RETURNING code",
        &.{ .{ .string = code }, .{ .string = user_id } },
    ) catch return false) orelse return false;
    return row.code.len > 0;
}

/// Go registration gate: client_configs key `needInvitationCodeRegister`
/// truthy ("1"/"true"/"yes", case-insensitive) requires a code.
pub fn needInvitationCodeRegister() bool {
    const drv = zent_db.getDriver() orelse return false;
    const row = (zent.sql_scan.queryOne(
        struct { value: []const u8 },
        core.getAllocator(),
        drv,
        "SELECT value FROM client_configs WHERE key = 'needInvitationCodeRegister'",
        &.{},
    ) catch return false) orelse return false;
    const v = std.mem.trim(u8, row.value, " \t\r\n");
    return std.ascii.eqlIgnoreCase(v, "1") or std.ascii.eqlIgnoreCase(v, "true") or std.ascii.eqlIgnoreCase(v, "yes");
}

pub const AppletRow = struct {
    id: []const u8,
    name: []const u8,
    app_id: []const u8,
    icon: []const u8,
    url: []const u8,
    md5: []const u8,
    size: i64,
    version: []const u8,
    priority: i32,
    status: i32,
    create_time: i64,
};

pub const AppletInput = struct {
    id: []const u8 = "",
    name: []const u8 = "",
    app_id: []const u8 = "",
    icon: []const u8 = "",
    url: []const u8 = "",
    md5: []const u8 = "",
    size: i64 = 0,
    version: []const u8 = "",
    priority: i32 = 0,
    status: i32 = 0,
};

fn genAppletId(allocator: std.mem.Allocator) ![]u8 {
    var bytes: [8]u8 = undefined;
    core.secureRandomBytes(&bytes);
    return std.fmt.allocPrint(allocator, "applet_{x}", .{std.mem.readInt(u64, &bytes, .big)});
}

pub fn addApplet(allocator: std.mem.Allocator, input: AppletInput) ![]const u8 {
    const drv = zent_db.getDriver() orelse return error.DbNotInitialized;
    const id = if (input.id.len > 0) try allocator.dupe(u8, input.id) else try genAppletId(allocator);
    errdefer allocator.free(id);
    _ = try drv.exec(
        "INSERT INTO applets (id, name, app_id, icon, url, md5, size, version, priority, status) " ++
            "VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10)",
        &.{
            .{ .string = id },         .{ .string = input.name },    .{ .string = input.app_id },
            .{ .string = input.icon }, .{ .string = input.url },     .{ .string = input.md5 },
            .{ .int = input.size },    .{ .string = input.version }, .{ .int = input.priority },
            .{ .int = input.status },
        },
    );
    return id;
}

pub const AppletUpdateInput = struct {
    id: []const u8,
    name: ?[]const u8 = null,
    app_id: ?[]const u8 = null,
    icon: ?[]const u8 = null,
    url: ?[]const u8 = null,
    md5: ?[]const u8 = null,
    size: ?i64 = null,
    version: ?[]const u8 = null,
    priority: ?i32 = null,
    status: ?i32 = null,
};

/// Partial update (Go uses wrapper fields): fields left null keep their
/// current values — implemented as read-merge-write so no typed-null
/// driver params are needed.
pub fn updateApplet(input: AppletUpdateInput) !bool {
    const drv = zent_db.getDriver() orelse return error.DbNotInitialized;
    const allocator = core.getAllocator();
    const current = (try zent.sql_scan.queryOne(
        AppletRow,
        allocator,
        drv,
        "SELECT id, name, app_id, icon, url, md5, size, version, priority, status, " ++
            "EXTRACT(EPOCH FROM create_time)::bigint AS create_time FROM applets WHERE id = $1",
        &.{.{ .string = input.id }},
    )) orelse return false;

    const row = (try zent.sql_scan.queryOne(
        struct { id: []const u8 },
        allocator,
        drv,
        "UPDATE applets SET name = $2, app_id = $3, icon = $4, url = $5, md5 = $6, " ++
            "size = $7, version = $8, priority = $9, status = $10 WHERE id = $1 RETURNING id",
        &.{
            .{ .string = input.id },
            .{ .string = input.name orelse current.name },
            .{ .string = input.app_id orelse current.app_id },
            .{ .string = input.icon orelse current.icon },
            .{ .string = input.url orelse current.url },
            .{ .string = input.md5 orelse current.md5 },
            .{ .int = input.size orelse current.size },
            .{ .string = input.version orelse current.version },
            .{ .int = input.priority orelse current.priority },
            .{ .int = input.status orelse current.status },
        },
    )) orelse return false;
    return row.id.len > 0;
}

pub fn deleteApplets(ids: []const []const u8) !void {
    const drv = zent_db.getDriver() orelse return error.DbNotInitialized;
    for (ids) |id| {
        _ = try drv.exec("DELETE FROM applets WHERE id = $1", &.{.{ .string = id }});
    }
}

pub fn searchApplets(allocator: std.mem.Allocator, keyword: []const u8, offset: i64, limit: i64) ![]AppletRow {
    const drv = zent_db.getDriver() orelse return error.DbNotInitialized;
    const pattern = try ipPattern(allocator, keyword);
    defer allocator.free(pattern);
    var rows = try zent.sql_scan.queryAll(
        AppletRow,
        allocator,
        drv,
        "SELECT id, name, app_id, icon, url, md5, size, version, priority, status, " ++
            "EXTRACT(EPOCH FROM create_time)::bigint AS create_time FROM applets " ++
            "WHERE ($1::text = $2::text OR name ILIKE $3::text OR app_id ILIKE $3::text) " ++
            "ORDER BY priority ASC, create_time DESC LIMIT $4 OFFSET $5",
        &.{ .{ .string = keyword }, .{ .string = "" }, .{ .string = pattern }, .{ .int = limit }, .{ .int = offset } },
    );
    return rows.toOwnedSlice();
}

pub fn countApplets(keyword: []const u8) i64 {
    const drv = zent_db.getDriver() orelse return 0;
    const allocator = core.getAllocator();
    const pattern = ipPattern(allocator, keyword) catch return 0;
    defer allocator.free(pattern);
    const row = (zent.sql_scan.queryOne(
        struct { total: i64 },
        allocator,
        drv,
        "SELECT COUNT(*) AS total FROM applets WHERE ($1::text = $2::text OR name ILIKE $3::text OR app_id ILIKE $3::text)",
        &.{ .{ .string = keyword }, .{ .string = "" }, .{ .string = pattern } },
    ) catch return 0) orelse return 0;
    return row.total;
}

/// Latest release for a platform: Go sorts by (latest DESC, _id DESC).
pub fn latestAppVersion(platform: []const u8) ?AppVersion {
    const drv = zent_db.getDriver() orelse return null;
    const row = (zent.sql_scan.queryOne(
        AppVersion,
        core.getAllocator(),
        drv,
        "SELECT id, platform, version AS version_str, url, description, is_force, is_latest, is_hot, " ++
            "EXTRACT(EPOCH FROM create_time)::bigint AS create_time FROM app_versions WHERE platform = $1 " ++
            "ORDER BY is_latest DESC, id DESC LIMIT 1",
        &.{.{ .string = platform }},
    ) catch return null) orelse return null;
    return row;
}

// ============================================================
// Client-config KV (admin set/get/del over client_configs rows)
// ============================================================

pub const KvRow = struct {
    key: []const u8,
    value: []const u8,
};

pub fn setClientConfigs(entries: []const KvRow) !void {
    const drv = zent_db.getDriver() orelse return error.DbNotInitialized;
    for (entries) |e| {
        _ = try drv.exec(
            "INSERT INTO client_configs (key, value, update_time) VALUES ($1, $2, NOW()) " ++
                "ON CONFLICT (key) DO UPDATE SET value = EXCLUDED.value, update_time = NOW()",
            &.{ .{ .string = e.key }, .{ .string = e.value } },
        );
    }
}

pub fn deleteClientConfigs(keys: []const []const u8) !void {
    const drv = zent_db.getDriver() orelse return error.DbNotInitialized;
    for (keys) |key| {
        _ = try drv.exec("DELETE FROM client_configs WHERE key = $1", &.{.{ .string = key }});
    }
}

/// Admin-visible KV rows (internal toggles such as allow_register stay hidden).
pub fn getClientConfigMap(allocator: std.mem.Allocator) ![]KvRow {
    const drv = zent_db.getDriver() orelse return error.DbNotInitialized;
    var rows = try zent.sql_scan.queryAll(
        KvRow,
        allocator,
        drv,
        "SELECT key, value FROM client_configs WHERE key NOT IN ('allow_register', 'config_manager_enabled') ORDER BY key",
        &.{},
    );
    return rows.toOwnedSlice();
}

// ============================================================
// Registration / login statistics (chat admin /statistic/*)
// ============================================================

pub const DayCountRow = struct {
    day: []const u8,
    count: i64,
};

/// Registrations in [start_ms, end_ms] (ms truncated to seconds):
/// total + per-day counts keyed `YYYY-MM-DD`.
pub fn newUserCountRange(allocator: std.mem.Allocator, start_ms: i64, end_ms: i64) !struct { total: i64, days: []DayCountRow } {
    const drv = zent_db.getDriver() orelse return error.DbNotInitialized;
    const start_s = @divTrunc(start_ms, 1000);
    const end_s = @divTrunc(end_ms, 1000);
    const total_row = (try zent.sql_scan.queryOne(
        struct { total: i64 },
        allocator,
        drv,
        "SELECT COUNT(*) AS total FROM users WHERE create_time >= to_timestamp($1) AND create_time < to_timestamp($2) + INTERVAL '1 second'",
        &.{ .{ .int = start_s }, .{ .int = end_s } },
    )) orelse return .{ .total = 0, .days = &.{} };
    var days = try zent.sql_scan.queryAll(
        DayCountRow,
        allocator,
        drv,
        "SELECT to_char(create_time, 'YYYY-MM-DD') AS day, COUNT(*) AS count FROM users " ++
            "WHERE create_time >= to_timestamp($1) AND create_time < to_timestamp($2) + INTERVAL '1 second' GROUP BY day ORDER BY day",
        &.{ .{ .int = start_s }, .{ .int = end_s } },
    );
    return .{ .total = total_row.total, .days = try days.toOwnedSlice() };
}

/// Distinct logged-in users in [start_ms, end_ms] (auth_tokens.created_at
/// is the login record): total distinct + per-day distinct counts.
pub fn loginUserCountRange(allocator: std.mem.Allocator, start_ms: i64, end_ms: i64) !struct { total: i64, days: []DayCountRow } {
    const drv = zent_db.getDriver() orelse return error.DbNotInitialized;
    const start_s = @divTrunc(start_ms, 1000);
    const end_s = @divTrunc(end_ms, 1000);
    const total_row = (try zent.sql_scan.queryOne(
        struct { total: i64 },
        allocator,
        drv,
        "SELECT COUNT(DISTINCT user_id) AS total FROM auth_tokens WHERE created_at >= to_timestamp($1) AND created_at < to_timestamp($2) + INTERVAL '1 second'",
        &.{ .{ .int = start_s }, .{ .int = end_s } },
    )) orelse return .{ .total = 0, .days = &.{} };
    var days = try zent.sql_scan.queryAll(
        DayCountRow,
        allocator,
        drv,
        "SELECT to_char(created_at, 'YYYY-MM-DD') AS day, COUNT(DISTINCT user_id) AS count FROM auth_tokens " ++
            "WHERE created_at >= to_timestamp($1) AND created_at < to_timestamp($2) + INTERVAL '1 second' GROUP BY day ORDER BY day",
        &.{ .{ .int = start_s }, .{ .int = end_s } },
    );
    return .{ .total = total_row.total, .days = try days.toOwnedSlice() };
}

// ============================================================
// Phase 119: multi-admin accounts (/account/add_admin etc.)
// ============================================================

pub const AdminRow = struct {
    user_id: []const u8,
    account: []const u8,
    nickname: []const u8,
    face_url: []const u8,
    level: i32,
    create_time: i64,
};

pub const AdminAuthRow = struct {
    user_id: []const u8,
    account: []const u8,
    password_hash: []const u8,
    nickname: []const u8,
    face_url: []const u8,
    level: i32,
    create_time: i64,
};

/// Seed/sync the super-admin row (level 100) for the built-in admin user.
/// Called from ensureAdminSeed with the same hash stored on the users row,
/// so secret rotation keeps both stores in step.
pub fn ensureSuperAdminAccount(user_id: []const u8, account: []const u8, password_hash: []const u8) !void {
    const drv = zent_db.getDriver() orelse return error.DbNotInitialized;
    _ = try drv.exec(
        "INSERT INTO admin_accounts (user_id, account, password_hash, nickname, face_url, level) " ++
            "VALUES ($1, $2, $3, 'Administrator', '', 100) " ++
            "ON CONFLICT (user_id) DO UPDATE SET account = EXCLUDED.account, password_hash = EXCLUDED.password_hash",
        &.{ .{ .string = user_id }, .{ .string = account }, .{ .string = password_hash } },
    );
}

pub fn getAdminByAccount(account: []const u8) ?AdminAuthRow {
    const drv = zent_db.getDriver() orelse return null;
    const row = (zent.sql_scan.queryOne(
        AdminAuthRow,
        core.getAllocator(),
        drv,
        "SELECT user_id, account, password_hash, nickname, face_url, level, " ++
            "EXTRACT(EPOCH FROM create_time)::bigint AS create_time FROM admin_accounts WHERE account = $1",
        &.{.{ .string = account }},
    ) catch return null) orelse return null;
    return row;
}

pub fn getAdminByUserId(user_id: []const u8) ?AdminRow {
    const drv = zent_db.getDriver() orelse return null;
    const row = (zent.sql_scan.queryOne(
        AdminRow,
        core.getAllocator(),
        drv,
        "SELECT user_id, account, nickname, face_url, level, " ++
            "EXTRACT(EPOCH FROM create_time)::bigint AS create_time FROM admin_accounts WHERE user_id = $1",
        &.{.{ .string = user_id }},
    ) catch return null) orelse return null;
    return row;
}

/// True when `user_id` is a super admin (level 100). The seeded IM admin
/// (`admin`) counts even before its mirror row exists (pre-migration DBs).
pub fn isSuperAdmin(user_id: []const u8) bool {
    if (getAdminByUserId(user_id)) |row| return row.level == 100;
    return std.mem.eql(u8, user_id, "admin");
}

/// Unified admin predicate (Phase 121): an admin_accounts row OR the legacy
/// users.app_manager_level == 1 marker. Robot/system accounts (level 2 and
/// above) are deliberately excluded from the admin role.
pub fn isAdminUser(user_id: []const u8) bool {
    if (getAdminByUserId(user_id) != null) return true;
    const drv = zent_db.getDriver() orelse return std.mem.eql(u8, user_id, "admin");
    const row = (zent.sql_scan.queryOne(
        struct { app_manager_level: i64 },
        core.getAllocator(),
        drv,
        "SELECT app_manager_level::bigint AS app_manager_level FROM users WHERE user_id = $1",
        &.{.{ .string = user_id }},
    ) catch return false) orelse return false;
    return row.app_manager_level == 1;
}

pub fn addAdminAccount(user_id: []const u8, account: []const u8, password_hash: []const u8, nickname: []const u8, face_url: []const u8, level: i32) !void {
    const drv = zent_db.getDriver() orelse return error.DbNotInitialized;
    _ = try drv.exec(
        "INSERT INTO admin_accounts (user_id, account, password_hash, nickname, face_url, level) " ++
            "VALUES ($1, $2, $3, $4, $5, $6)",
        &.{
            .{ .string = user_id },  .{ .string = account },  .{ .string = password_hash },
            .{ .string = nickname }, .{ .string = face_url }, .{ .int = level },
        },
    );
}

pub fn deleteAdminAccounts(user_ids: []const []const u8) !void {
    const drv = zent_db.getDriver() orelse return error.DbNotInitialized;
    for (user_ids) |uid| {
        _ = try drv.exec("DELETE FROM admin_accounts WHERE user_id = $1", &.{.{ .string = uid }});
        _ = try drv.exec("UPDATE users SET app_manager_level = 0 WHERE user_id = $1", &.{.{ .string = uid }});
    }
}

pub fn searchAdminAccounts(allocator: std.mem.Allocator, offset: i64, limit: i64) ![]AdminRow {
    const drv = zent_db.getDriver() orelse return error.DbNotInitialized;
    var rows = try zent.sql_scan.queryAll(
        AdminRow,
        allocator,
        drv,
        "SELECT user_id, account, nickname, face_url, level, " ++
            "EXTRACT(EPOCH FROM create_time)::bigint AS create_time FROM admin_accounts " ++
            "ORDER BY level DESC, create_time ASC LIMIT $1 OFFSET $2",
        &.{ .{ .int = limit }, .{ .int = offset } },
    );
    return rows.toOwnedSlice();
}

pub fn countAdminAccounts() i64 {
    const drv = zent_db.getDriver() orelse return 0;
    const row = (zent.sql_scan.queryOne(
        struct { total: i64 },
        core.getAllocator(),
        drv,
        "SELECT COUNT(*) AS total FROM admin_accounts",
        &.{},
    ) catch return 0) orelse return 0;
    return row.total;
}

pub const AdminUpdateInput = struct {
    account: ?[]const u8 = null,
    password_hash: ?[]const u8 = null,
    face_url: ?[]const u8 = null,
    nickname: ?[]const u8 = null,
    level: ?i32 = null,
};

/// Partial admin-row update (read-merge-write; false when no such admin).
pub fn updateAdminAccount(user_id: []const u8, input: AdminUpdateInput) !bool {
    const drv = zent_db.getDriver() orelse return error.DbNotInitialized;
    const allocator = core.getAllocator();
    const current = (try zent.sql_scan.queryOne(
        AdminAuthRow,
        allocator,
        drv,
        "SELECT user_id, account, password_hash, nickname, face_url, level, " ++
            "EXTRACT(EPOCH FROM create_time)::bigint AS create_time FROM admin_accounts WHERE user_id = $1",
        &.{.{ .string = user_id }},
    )) orelse return false;
    const row = (try zent.sql_scan.queryOne(
        struct { user_id: []const u8 },
        allocator,
        drv,
        "UPDATE admin_accounts SET account = $2, password_hash = $3, face_url = $4, nickname = $5, level = $6 " ++
            "WHERE user_id = $1 RETURNING user_id",
        &.{
            .{ .string = user_id },
            .{ .string = input.account orelse current.account },
            .{ .string = input.password_hash orelse current.password_hash },
            .{ .string = input.face_url orelse current.face_url },
            .{ .string = input.nickname orelse current.nickname },
            .{ .int = input.level orelse current.level },
        },
    )) orelse return false;
    return row.user_id.len > 0;
}

pub fn setUserManagerLevel(user_id: []const u8, level: i32) !void {
    const drv = zent_db.getDriver() orelse return error.DbNotInitialized;
    _ = try drv.exec(
        "UPDATE users SET app_manager_level = $2 WHERE user_id = $1",
        &.{ .{ .string = user_id }, .{ .int = level } },
    );
}

pub fn changeAdminPasswordHash(user_id: []const u8, password_hash: []const u8) !void {
    const drv = zent_db.getDriver() orelse return error.DbNotInitialized;
    _ = try drv.exec(
        "UPDATE admin_accounts SET password_hash = $2 WHERE user_id = $1",
        &.{ .{ .string = user_id }, .{ .string = password_hash } },
    );
}

// ============================================================
// Phase 120: config-center documents (/config/*)
// One JSON document per config section; absent = config.yaml value.
// The enable flag mirrors Go's etcd EnableConfigCenterKey.
// ============================================================

pub const ConfigDocRow = struct {
    name: []const u8,
    data: []const u8,
};

pub fn getConfigDocument(name: []const u8) ?[]const u8 {
    const drv = zent_db.getDriver() orelse return null;
    const row = (zent.sql_scan.queryOne(
        struct { data: []const u8 },
        core.getAllocator(),
        drv,
        "SELECT data FROM config_documents WHERE name = $1",
        &.{.{ .string = name }},
    ) catch return null) orelse return null;
    return row.data;
}

pub fn setConfigDocument(name: []const u8, data: []const u8) !void {
    const drv = zent_db.getDriver() orelse return error.DbNotInitialized;
    _ = try drv.exec(
        "INSERT INTO config_documents (name, data, updated_at) VALUES ($1, $2, NOW()) " ++
            "ON CONFLICT (name) DO UPDATE SET data = EXCLUDED.data, updated_at = NOW()",
        &.{ .{ .string = name }, .{ .string = data } },
    );
}

pub fn deleteConfigDocument(name: []const u8) !void {
    const drv = zent_db.getDriver() orelse return error.DbNotInitialized;
    _ = try drv.exec("DELETE FROM config_documents WHERE name = $1", &.{.{ .string = name }});
}

pub fn clearConfigDocuments() !void {
    const drv = zent_db.getDriver() orelse return error.DbNotInitialized;
    _ = try drv.exec("DELETE FROM config_documents", &.{});
}

pub fn getClientConfigValue(key: []const u8) ?[]const u8 {
    const drv = zent_db.getDriver() orelse return null;
    const row = (zent.sql_scan.queryOne(
        struct { value: []const u8 },
        core.getAllocator(),
        drv,
        "SELECT value FROM client_configs WHERE key = $1",
        &.{.{ .string = key }},
    ) catch return null) orelse return null;
    return row.value;
}

/// Mirrors Go GetEnableConfigManager: disabled unless explicitly enabled.
pub fn configManagerEnabled() bool {
    const v = getClientConfigValue("config_manager_enabled") orelse return false;
    return std.mem.eql(u8, v, "1") or std.mem.eql(u8, v, "true");
}

pub fn setConfigManagerEnabled(enabled: bool) !void {
    try setClientConfigs(&.{.{ .key = "config_manager_enabled", .value = if (enabled) "1" else "0" }});
}
