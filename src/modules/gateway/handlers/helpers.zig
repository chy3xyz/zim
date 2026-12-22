const std = @import("std");
const zmodu = @import("zmodu");
const http = zmodu.http;
const core = @import("core");
const auth_mod = @import("../../auth/api.zig");
const user_mod = @import("../../user/api.zig");
const user_model = @import("../../user/model.zig");
const admin_mod = @import("../../admin/service.zig");
const message_mod = @import("../../message/api.zig");

/// Valid 24-hex ObjectID-shaped token: upstream clients validate the format
/// before deciding whether a version log can be continued.
pub const sync_version_id = "7f3c9a2e4b1d000000000001";

/// Client IP for rate limits and IP bans. Proxy headers win (zmodu
/// RequestUtil.getRealIp: X-Real-IP / X-Forwarded-For); when none are
/// present (direct deployment without nginx) fall back to the accepted TCP
/// peer address carried on the request stream. Returns "unknown" only when
/// neither exists (in-memory Testkit dispatch).
pub fn clientIp(ctx: *http.Context) []const u8 {
    const hdr = http.RequestUtil.getRealIp(ctx);
    if (!std.mem.eql(u8, hdr, "unknown")) return hdr;
    const stream = ctx.stream orelse return "unknown";
    var raw: [128]u8 align(@alignOf(std.posix.sockaddr)) = undefined;
    var len: std.posix.socklen_t = @intCast(raw.len);
    std.posix.getpeername(stream.socket.handle, @ptrCast(&raw), &len) catch return "unknown";
    const in: *const std.posix.sockaddr.in = @ptrCast(@alignCast(&raw));
    if (in.family != std.posix.AF.INET) return "unknown";
    const octets: *const [4]u8 = @ptrCast(&in.addr);
    return std.fmt.allocPrint(ctx.arenaAlloc(), "{d}.{d}.{d}.{d}", .{ octets[0], octets[1], octets[2], octets[3] }) catch "unknown";
}

pub fn syncVersion() u64 {
    return @intCast(core.unixNowMillis());
}

pub fn sendOk(ctx: *http.Context, data: anytype) !void {
    try ctx.jsonStruct(200, .{ .errCode = 0, .errMsg = "", .data = data });
}

/// Send a pre-serialized `data` JSON payload (e.g. dynamic maps) inside the
/// standard `{errCode, errMsg, data}` envelope.
pub fn sendOkDataJson(ctx: *http.Context, data_json: []const u8) !void {
    ctx.status_code = 200;
    try ctx.setHeader("Content-Type", "application/json");
    try ctx.response_body.appendSlice(ctx.allocator, "{\"errCode\":0,\"errMsg\":\"\",\"data\":");
    try ctx.response_body.appendSlice(ctx.allocator, data_json);
    try ctx.response_body.appendSlice(ctx.allocator, "}");
    ctx.responded = true;
}

pub fn appendDayCountJson(allocator: std.mem.Allocator, json: *std.ArrayList(u8), days: []const message_mod.DayCount) !void {
    var num_buf: [32]u8 = undefined;
    try json.appendSlice(allocator, "{");
    for (days, 0..) |d, i| {
        if (i > 0) try json.appendSlice(allocator, ",");
        try json.appendSlice(allocator, "\"");
        try json.appendSlice(allocator, d.day);
        try json.appendSlice(allocator, "\":");
        try json.appendSlice(allocator, std.fmt.bufPrint(&num_buf, "{d}", .{d.count}) catch unreachable);
    }
    try json.appendSlice(allocator, "}");
}

pub fn appendEscapedString(allocator: std.mem.Allocator, json: *std.ArrayList(u8), s: []const u8) !void {
    for (s) |ch| {
        switch (ch) {
            '"' => try json.appendSlice(allocator, "\\\""),
            '\\' => try json.appendSlice(allocator, "\\\\"),
            '\n' => try json.appendSlice(allocator, "\\n"),
            '\r' => try json.appendSlice(allocator, "\\r"),
            '\t' => try json.appendSlice(allocator, "\\t"),
            else => try json.append(allocator, ch),
        }
    }
}

pub fn sendFail(ctx: *http.Context, code: i32, msg: []const u8) !void {
    try ctx.jsonStruct(200, .{ .errCode = code, .errMsg = msg, .data = null });
}

/// Paths that skip token validation (OpenIM auth entrypoints + ops endpoints).
const public_paths = [_][]const u8{
    "/auth/get_admin_token",
    "/auth/parse_token",
    "/account/login",
    "/account/register",
    "/account/code/send",
    "/account/code/verify",
    "/health",
    "/live",
    "/ready",
    "/openapi.json",
    "/msg/get_server_time",
    "/metrics",
    "/organization/import/template",
    // SFU webhook bridge: infrastructure caller, authenticated by the
    // X-SFU-Secret shared secret inside the handler.
    "/rtc-meeting/sfu/webhook",
    // Admin login: authenticates inside the handler (admin account
    // password + admin-row check), like /auth/get_admin_token.
    "/admin/login",
};

pub fn isPublicPath(path: []const u8) bool {
    for (public_paths) |p| {
        if (std.mem.eql(u8, path, p)) return true;
    }
    return false;
}

/// Method-aware variant: the xlsx import template download is public
/// (GET, like Go's BatchImportTemplate), while POSTing imports on the
/// same path stays behind token + admin-secret checks in the handler.
pub fn isPublicPathForMethod(path: []const u8, method: anytype) bool {
    if (std.mem.eql(u8, path, "/user/import/xlsx")) {
        return std.mem.eql(u8, @tagName(method), "GET");
    }
    return isPublicPath(path);
}

pub fn getBearerToken(ctx: *http.Context) ?[]const u8 {
    if (ctx.header("token")) |v| return v;
    if (ctx.header("authorization")) |v| {
        if (std.mem.startsWith(u8, v, "Bearer ")) return v[7..];
        return v;
    }
    return null;
}

/// Resolve the caller identity from the request token. Handlers must use this
/// instead of trusting user IDs supplied in the JSON body. jwtAuthMiddleware
/// caches the already-verified user on the request (`auth_user_id`), so the
/// hot path avoids a second token-cache lookup/parse.
pub fn getAuthenticatedUserID(ctx: *http.Context) ?[]const u8 {
    if (ctx.getAttr("auth_user_id")) |uid| {
        if (uid.len > 0) return uid;
    }
    const token = getBearerToken(ctx) orelse return null;
    const info = auth_mod.parseToken(token) catch return null;
    return info.user_id;
}

/// Unified admin gate (Phase 121). The admin token is the single credential:
/// its owner must hold the admin role (admin_accounts row OR legacy
/// users.app_manager_level == 1). Robot/system accounts (level 2) are not
/// admins. The legacy `X-Admin-Secret` header is accepted but ignored; the
/// secret only bootstraps tokens via /admin/login and /auth/get_admin_token.
pub fn requireAdminCaller(ctx: *http.Context) ?[]const u8 {
    const caller = getAuthenticatedUserID(ctx) orelse return null;
    if (admin_mod.isAdminUser(caller)) return caller;
    return null;
}

/// Reject cross-user operations before they reach the service layer.
pub fn ensureRequestUser(ctx: *http.Context, requested_user_id: []const u8) !void {
    const caller = getAuthenticatedUserID(ctx) orelse {
        try sendFail(ctx, 401, "Unauthorized");
        return error.Unauthorized;
    };
    if (!std.mem.eql(u8, caller, requested_user_id)) {
        // Administrators operate on any account (panel user management
        // flows through the same self-service endpoints with admin tokens).
        const caller_user = user_mod.getUser(caller) catch null;
        if (caller_user == null or caller_user.?.app_manager_level != user_model.APP_MANAGER_ADMIN) {
            try sendFail(ctx, core.ErrorCode.forbidden, "cannot operate on another user");
            return error.Forbidden;
        }
    }
}

/// Administrative business APIs require an administrator token.
pub fn ensureAppManager(ctx: *http.Context) ![]const u8 {
    const caller = getAuthenticatedUserID(ctx) orelse {
        try sendFail(ctx, 401, "Unauthorized");
        return error.Unauthorized;
    };
    const user = user_mod.getUser(caller) catch null;
    if (user == null or user.?.app_manager_level != user_model.APP_MANAGER_ADMIN) {
        try sendFail(ctx, core.ErrorCode.forbidden, "app manager required");
        return error.Forbidden;
    }
    return caller;
}
