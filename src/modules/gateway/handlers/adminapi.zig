// Domain handlers: admin surface (Phase 89 — Go open-im-chat aligned).
// Routes live in ../handlers.zig `admin_routes`.
//
// Auth model: these routes are NOT in the public whitelist, so authMiddleware
// already requires a valid token; on top of that every handler verifies the
// `X-Admin-Secret` header against the server's [jwt] secret — the same
// admin credential the admin panel already holds for /auth/get_admin_token.

const std = @import("std");
const core = @import("core");
const zmodu = @import("zmodu");
const http = zmodu.http;
const admin_mod = @import("../../admin.zig");
const auth_mod = @import("../../auth.zig");
const config_mod = @import("../../config.zig");
const group_mod = @import("../../group.zig");
const user_mod = @import("../../user.zig");
const user_model = @import("../../user/model.zig");
const GatewayRoutes = @import("../handlers.zig").GatewayRoutes;
const dto = @import("../dto.zig");
const helpers = @import("helpers.zig");
const sendOk = helpers.sendOk;
const sendFail = helpers.sendFail;

/// Admin gate: valid token (authMiddleware) + admin secret header + app manager.
/// Returns the authenticated operator (the audit actor) on success.
fn requireAdminCaller(ctx: *http.Context) ?[]const u8 {
    const cfg = config_mod.getConfig();
    const admin_secret = config_mod.effectiveAdminSecret(cfg);
    if (config_mod.isWeakJwtSecret(admin_secret)) return null;
    const provided = ctx.header("X-Admin-Secret") orelse return null;
    // Constant-time: a byte-diff compare (core.secretEquals) instead of
    // std.mem.eql's early exit.
    if (!core.secretEquals(provided, admin_secret)) return null;
    // A valid token is not enough: the token owner must be an app manager.
    const caller = helpers.getAuthenticatedUserID(ctx) orelse return null;
    const user = user_mod.getUser(caller) catch null;
    if (user == null or user.?.app_manager_level <= 0) return null;
    return caller;
}

fn requireAdmin(ctx: *http.Context) bool {
    return requireAdminCaller(ctx) != null;
}

pub fn handleAdminLogin(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    // Accepts the legacy zim shape {adminUserID, secret} and the Go
    // chat-panel shape {account, password}. The caller authenticates with
    // the *target admin's own password* (seeded root: the effective admin
    // secret; secondary admins: their account password) — no pre-existing
    // session or secret header is required, matching Go's Login RPC. The
    // resolved user must actually be an admin (admin_accounts row or
    // app-manager level), so ordinary users cannot mint admin sessions here.
    const LoginReq = struct {
        adminUserID: ?[]const u8 = null,
        account: ?[]const u8 = null,
        secret: ?[]const u8 = null,
        password: ?[]const u8 = null,
    };
    const req = ctx.bindJson(LoginReq) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    const provided_password = req.password orelse req.secret orelse return sendFail(ctx, 400, "password required");
    var user_id_buf: ?[]const u8 = null;
    if (req.account) |account| {
        if (admin_mod.persistence.getAdminByAccount(account)) |row| user_id_buf = row.user_id;
    }
    const user_id = user_id_buf orelse req.adminUserID orelse req.account orelse return sendFail(ctx, 400, "account required");

    const token_info = auth_mod.loginWithPassword(user_id, provided_password, 1) catch |err| {
        return sendFail(ctx, core.ErrorCode.unauthorized, @errorName(err));
    };
    const is_admin = admin_mod.persistence.getAdminByUserId(user_id) != null or blk: {
        const u = user_mod.getUser(user_id) catch break :blk false;
        break :blk u != null and u.?.app_manager_level > 0;
    };
    if (!is_admin) return sendFail(ctx, core.ErrorCode.unauthorized, "not an admin account");

    const admin_row = admin_mod.persistence.getAdminByUserId(user_id);
    const profile = user_mod.getUser(user_id) catch null;
    return sendOk(ctx, .{
        // Legacy zim fields (existing panel flows).
        .imToken = token_info.token,
        .userID = token_info.user_id,
        // Go LoginResp shape (adminAccount/adminToken/nickname/faceURL/level/adminUserID).
        .adminToken = token_info.token,
        .adminUserID = token_info.user_id,
        .adminAccount = if (admin_row) |r| r.account else user_id,
        .nickname = if (admin_row) |r| r.nickname else if (profile) |u| u.nickname else "",
        .faceURL = if (admin_row) |r| r.face_url else if (profile) |u| u.face_url else "",
        .level = if (admin_row) |r| r.level else 100,
    });
}

pub fn handleGetAllowRegister(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    if (!requireAdmin(ctx)) return sendFail(ctx, core.ErrorCode.unauthorized, "admin secret required");
    return sendOk(ctx, .{ .allowRegister = admin_mod.getAllowRegister() });
}

pub fn handleSetAllowRegister(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const Req = struct {
        allowRegister: bool,
    };
    const req = ctx.bindJson(Req) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    if (!requireAdmin(ctx)) return sendFail(ctx, core.ErrorCode.unauthorized, "admin secret required");
    admin_mod.persistence.setAllowRegister(req.allowRegister) catch |err| {
        return sendFail(ctx, core.ErrorCode.db_error, @errorName(err));
    };
    return sendOk(ctx, .{ .allowRegister = req.allowRegister });
}

pub fn handleBlockAdd(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const Req = struct {
        userID: []const u8,
        reason: []const u8 = "",
        /// Accepted for backward compatibility, never trusted: the audit actor
        /// is the authenticated operator. A mismatching value is rejected.
        operatorUserID: []const u8 = "",
    };
    const req = ctx.bindJson(Req) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    const caller = requireAdminCaller(ctx) orelse return sendFail(ctx, core.ErrorCode.unauthorized, "admin secret required");
    if (req.operatorUserID.len > 0 and !std.mem.eql(u8, req.operatorUserID, caller)) {
        return sendFail(ctx, core.ErrorCode.forbidden, "cannot record another operator");
    }
    admin_mod.persistence.blockUser(req.userID, req.reason, caller) catch |err| {
        return sendFail(ctx, core.ErrorCode.db_error, @errorName(err));
    };
    core.logJson(.{ .event = "admin_block_user", .operator = caller, .target = req.userID, .reason = req.reason });
    // Kick live sessions so the ban takes effect immediately.
    @import("../../websocket.zig").kickUser(req.userID, "account blocked by admin");
    // Other replicas may hold the socket; the origin instance skips itself.
    @import("../../ws_fanout.zig").publishKick(&.{req.userID});
    return sendOk(ctx, null);
}

pub fn handleBlockDel(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const Req = struct {
        userID: []const u8,
    };
    const req = ctx.bindJson(Req) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    if (!requireAdmin(ctx)) return sendFail(ctx, core.ErrorCode.unauthorized, "admin secret required");
    admin_mod.persistence.unblockUser(req.userID) catch |err| {
        return sendFail(ctx, core.ErrorCode.db_error, @errorName(err));
    };
    return sendOk(ctx, null);
}

/// Go BlockUserInfo camelCase shape with pagination totals.
const BlockUserView = struct {
    userID: []const u8,
    nickname: []const u8,
    faceURL: []const u8,
    gender: i64,
    reason: []const u8,
    operatorUserID: []const u8,
    createTime: i64,
};

pub fn handleBlockSearch(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const Req = struct {
        pageNumber: i32 = 1,
        showNumber: i32 = 20,
    };
    const req = ctx.bindJson(Req) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    if (!requireAdmin(ctx)) return sendFail(ctx, core.ErrorCode.unauthorized, "admin secret required");

    const offset: i64 = (@as(i64, req.pageNumber) - 1) * req.showNumber;
    const rows = admin_mod.persistence.searchBlocks(core.getAllocator(), offset, req.showNumber) catch |err| {
        return sendFail(ctx, core.ErrorCode.db_error, @errorName(err));
    };
    const total = admin_mod.persistence.countBlocks();

    var items = std.ArrayList(BlockUserView).empty;
    defer items.deinit(core.getAllocator());
    for (rows) |r| {
        try items.append(core.getAllocator(), .{
            .userID = r.user_id,
            .nickname = r.nickname,
            .faceURL = r.face_url,
            .gender = r.gender,
            .reason = r.reason,
            .operatorUserID = r.operator_user_id,
            .createTime = r.create_time,
        });
    }
    return sendOk(ctx, .{ .total = total, .blockInfos = items.items });
}

/// Registration toggle enforcement, called from handleAccountRegister.
pub fn checkRegisterAllowed(ctx: *http.Context) bool {
    if (admin_mod.getAllowRegister()) return true;
    sendFail(ctx, core.ErrorCode.forbidden, "registration is disabled");
    return false;
}

// ============================================================
// Phase 94: remaining open-im-chat admin APIs
// ============================================================

const Page = struct {
    pageNumber: i32 = 1,
    showNumber: i32 = 20,
};

fn resolvePage(req: anytype) struct { offset: i64, limit: i64 } {
    const pn: i32 = if (req.pagination) |p| p.pageNumber else (req.pageNumber orelse 1);
    const sn: i32 = if (req.pagination) |p| p.showNumber else (req.showNumber orelse 20);
    return .{
        .offset = (@as(i64, pn) - 1) * @as(i64, sn),
        .limit = sn,
    };
}

// ---- App release versions ------------------------------------------------

const AppVersionView = struct {
    id: []const u8,
    platform: []const u8,
    version: []const u8,
    url: []const u8,
    text: []const u8,
    force: bool,
    latest: bool,
    hot: bool,
    createTime: i64,
};

pub fn handleAddVersion(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const Req = struct {
        platform: []const u8,
        version: []const u8,
        url: []const u8 = "",
        text: []const u8 = "",
        force: bool = false,
        latest: bool = false,
        hot: bool = false,
        // Accepted for forward compatibility with the admin drawer; the
        // composite platform selector already encodes them in `platform`.
        language: ?[]const u8 = null,
        architecture: ?[]const u8 = null,
    };
    const req = ctx.bindJson(Req) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    if (!requireAdmin(ctx)) return sendFail(ctx, core.ErrorCode.unauthorized, "admin secret required");
    const id = admin_mod.persistence.addAppVersion(
        req.platform,
        req.version,
        req.url,
        req.text,
        req.force,
        req.latest,
        req.hot,
    ) catch |err| {
        return sendFail(ctx, core.ErrorCode.db_error, @errorName(err));
    };
    return sendOk(ctx, .{ .id = id });
}

pub fn handleUpdateVersion(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const Req = struct {
        id: []const u8,
        platform: []const u8 = "",
        version: []const u8 = "",
        url: []const u8 = "",
        text: []const u8 = "",
        force: bool = false,
        latest: bool = false,
        hot: bool = false,
    };
    const req = ctx.bindJson(Req) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    if (!requireAdmin(ctx)) return sendFail(ctx, core.ErrorCode.unauthorized, "admin secret required");
    const found = admin_mod.persistence.updateAppVersion(
        req.id,
        req.platform,
        req.version,
        req.url,
        req.text,
        req.force,
        req.latest,
        req.hot,
    ) catch |err| {
        return sendFail(ctx, core.ErrorCode.db_error, @errorName(err));
    };
    if (!found) return sendFail(ctx, 404, "version not found");
    return sendOk(ctx, null);
}

pub fn handleDeleteVersion(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const Req = struct {
        id: []const []const u8 = &.{},
    };
    const req = ctx.bindJson(Req) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    if (!requireAdmin(ctx)) return sendFail(ctx, core.ErrorCode.unauthorized, "admin secret required");
    if (req.id.len == 0) return sendOk(ctx, null);
    admin_mod.persistence.deleteAppVersions(req.id) catch |err| {
        return sendFail(ctx, core.ErrorCode.db_error, @errorName(err));
    };
    return sendOk(ctx, null);
}

pub fn handlePageVersions(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const Req = struct {
        platform: []const []const u8 = &.{},
        pagination: ?Page = null,
        pageNumber: ?i32 = null,
        showNumber: ?i32 = null,
    };
    const req = ctx.bindJson(Req) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    if (!requireAdmin(ctx)) return sendFail(ctx, core.ErrorCode.unauthorized, "admin secret required");
    const page = resolvePage(req);
    const rows = admin_mod.persistence.listAppVersions(core.getAllocator(), req.platform, page.offset, page.limit) catch |err| {
        return sendFail(ctx, core.ErrorCode.db_error, @errorName(err));
    };
    const total = admin_mod.persistence.countAppVersions(req.platform);

    var items = std.ArrayList(AppVersionView).empty;
    defer items.deinit(core.getAllocator());
    for (rows) |r| {
        try items.append(core.getAllocator(), .{
            .id = r.id,
            .platform = r.platform,
            .version = r.version_str,
            .url = r.url,
            .text = r.description,
            .force = r.is_force,
            .latest = r.is_latest,
            .hot = r.is_hot,
            .createTime = r.create_time,
        });
    }
    return sendOk(ctx, .{ .total = total, .versions = items.items });
}

// ---- Default friends / groups --------------------------------------------

const DefaultUserView = struct {
    userID: []const u8,
    user: dto.UserJson,
    createTime: i64,
};

pub fn handleDefaultUserAdd(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const Req = struct {
        userIDs: []const []const u8 = &.{},
    };
    const req = ctx.bindJson(Req) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    if (!requireAdmin(ctx)) return sendFail(ctx, core.ErrorCode.unauthorized, "admin secret required");
    admin_mod.persistence.addDefaultUsers(req.userIDs) catch |err| {
        return sendFail(ctx, core.ErrorCode.db_error, @errorName(err));
    };
    return sendOk(ctx, null);
}

pub fn handleDefaultUserDel(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const Req = struct {
        userIDs: []const []const u8 = &.{},
    };
    const req = ctx.bindJson(Req) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    if (!requireAdmin(ctx)) return sendFail(ctx, core.ErrorCode.unauthorized, "admin secret required");
    admin_mod.persistence.removeDefaultUsers(req.userIDs) catch |err| {
        return sendFail(ctx, core.ErrorCode.db_error, @errorName(err));
    };
    return sendOk(ctx, null);
}

pub fn handleDefaultUserSearch(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const Req = struct {
        keyword: []const u8 = "",
        pagination: ?Page = null,
        pageNumber: ?i32 = null,
        showNumber: ?i32 = null,
    };
    const req = ctx.bindJson(Req) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    if (!requireAdmin(ctx)) return sendFail(ctx, core.ErrorCode.unauthorized, "admin secret required");
    const page = resolvePage(req);
    const rows = admin_mod.persistence.listDefaultUsers(core.getAllocator(), req.keyword, page.offset, page.limit) catch |err| {
        return sendFail(ctx, core.ErrorCode.db_error, @errorName(err));
    };
    const total = admin_mod.persistence.countDefaultUsers(req.keyword);

    var items = std.ArrayList(DefaultUserView).empty;
    defer items.deinit(core.getAllocator());
    for (rows) |r| {
        const user = user_mod.getUser(r.id) catch null;
        if (user == null) continue;
        try items.append(core.getAllocator(), .{
            .userID = r.id,
            .user = dto.userToJson(user.?),
            .createTime = r.create_time,
        });
    }
    return sendOk(ctx, .{ .total = total, .users = items.items });
}

pub fn handleDefaultGroupAdd(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const Req = struct {
        groupIDs: []const []const u8 = &.{},
    };
    const req = ctx.bindJson(Req) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    if (!requireAdmin(ctx)) return sendFail(ctx, core.ErrorCode.unauthorized, "admin secret required");
    admin_mod.persistence.addDefaultGroups(req.groupIDs) catch |err| {
        return sendFail(ctx, core.ErrorCode.db_error, @errorName(err));
    };
    return sendOk(ctx, null);
}

pub fn handleDefaultGroupDel(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const Req = struct {
        groupIDs: []const []const u8 = &.{},
    };
    const req = ctx.bindJson(Req) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    if (!requireAdmin(ctx)) return sendFail(ctx, core.ErrorCode.unauthorized, "admin secret required");
    admin_mod.persistence.removeDefaultGroups(req.groupIDs) catch |err| {
        return sendFail(ctx, core.ErrorCode.db_error, @errorName(err));
    };
    return sendOk(ctx, null);
}

pub fn handleDefaultGroupSearch(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const Req = struct {
        keyword: []const u8 = "",
        pagination: ?Page = null,
        pageNumber: ?i32 = null,
        showNumber: ?i32 = null,
    };
    const req = ctx.bindJson(Req) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    if (!requireAdmin(ctx)) return sendFail(ctx, core.ErrorCode.unauthorized, "admin secret required");
    const page = resolvePage(req);
    const rows = admin_mod.persistence.listDefaultGroups(core.getAllocator(), req.keyword, page.offset, page.limit) catch |err| {
        return sendFail(ctx, core.ErrorCode.db_error, @errorName(err));
    };
    const total = admin_mod.persistence.countDefaultGroups(req.keyword);

    var items = std.ArrayList(dto.GroupJson).empty;
    defer items.deinit(core.getAllocator());
    for (rows) |r| {
        const group = group_mod.getGroup(r.id) orelse continue;
        try items.append(core.getAllocator(), dto.groupToJson(group));
    }
    return sendOk(ctx, .{ .total = total, .groups = items.items });
}

// ---- Notification accounts ----------------------------------------------

const NotificationAccountView = struct {
    userID: []const u8,
    nickName: []const u8,
    faceURL: []const u8,
    createTime: i64,
};

pub fn handleAddNotificationAccount(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const Req = struct {
        userID: []const u8,
        nickName: ?[]const u8 = null,
        nickname: ?[]const u8 = null,
        faceURL: []const u8 = "",
    };
    const req = ctx.bindJson(Req) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    if (!requireAdmin(ctx)) return sendFail(ctx, core.ErrorCode.unauthorized, "admin secret required");
    const nickname = req.nickName orelse req.nickname orelse "";
    admin_mod.persistence.addNotificationAccount(req.userID, nickname, req.faceURL) catch |err| {
        return sendFail(ctx, core.ErrorCode.db_error, @errorName(err));
    };
    return sendOk(ctx, null);
}

pub fn handleUpdateNotificationAccount(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const Req = struct {
        userID: []const u8,
        nickName: ?[]const u8 = null,
        nickname: ?[]const u8 = null,
        faceURL: ?[]const u8 = null,
    };
    const req = ctx.bindJson(Req) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    if (!requireAdmin(ctx)) return sendFail(ctx, core.ErrorCode.unauthorized, "admin secret required");
    const nickname = req.nickName orelse req.nickname;
    const found = admin_mod.persistence.updateNotificationAccount(req.userID, nickname, req.faceURL) catch |err| {
        return sendFail(ctx, core.ErrorCode.db_error, @errorName(err));
    };
    if (!found) return sendFail(ctx, 404, "notification account not found");
    return sendOk(ctx, null);
}

pub fn handleSearchNotificationAccounts(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const Req = struct {
        keyword: []const u8 = "",
        pagination: ?Page = null,
        pageNumber: ?i32 = null,
        showNumber: ?i32 = null,
    };
    const req = ctx.bindJson(Req) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    if (!requireAdmin(ctx)) return sendFail(ctx, core.ErrorCode.unauthorized, "admin secret required");
    const page = resolvePage(req);
    const rows = admin_mod.persistence.listNotificationAccounts(core.getAllocator(), req.keyword, page.offset, page.limit) catch |err| {
        return sendFail(ctx, core.ErrorCode.db_error, @errorName(err));
    };
    const total = admin_mod.persistence.countNotificationAccounts(req.keyword);

    var items = std.ArrayList(NotificationAccountView).empty;
    defer items.deinit(core.getAllocator());
    for (rows) |r| {
        try items.append(core.getAllocator(), .{
            .userID = r.user_id,
            .nickName = r.nickname,
            .faceURL = r.face_url,
            .createTime = r.create_time,
        });
    }
    return sendOk(ctx, .{ .total = total, .notificationAccounts = items.items });
}

// ---- App logs deletion ---------------------------------------------------

pub fn handleDeleteLogs(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const Req = struct {
        logIDs: []const []const u8 = &.{},
    };
    const req = ctx.bindJson(Req) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    if (!requireAdmin(ctx)) return sendFail(ctx, core.ErrorCode.unauthorized, "admin secret required");
    admin_mod.persistence.deleteLogs(req.logIDs) catch |err| {
        return sendFail(ctx, core.ErrorCode.db_error, @errorName(err));
    };
    return sendOk(ctx, null);
}

// ---- Admin user management (open-im-chat account-service aliases) --------

pub fn handleAdminResetPassword(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const Req = struct {
        userID: []const u8,
        newPassword: []const u8,
    };
    const req = ctx.bindJson(Req) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    if (!requireAdmin(ctx)) return sendFail(ctx, core.ErrorCode.unauthorized, "admin secret required");
    if (req.newPassword.len < 6) return sendFail(ctx, 400, "new password too short");
    const ok = auth_mod.resetPassword(req.userID, req.newPassword) catch |err| {
        return sendFail(ctx, core.ErrorCode.reset_password, @errorName(err));
    };
    if (!ok) return sendFail(ctx, 404, "user not found");
    return sendOk(ctx, .{ .success = true });
}

// ============================================================
// Phase 118: open-im-chat admin parity batch (IP limits, invitation
// codes, applets, latest version, client-config KV, statistics,
// default-user/group find). Contracts verified against the public
// open-im-chat admin proto + rpc implementations.
// ============================================================

const IpForbiddenView = struct {
    ip: []const u8,
    limitRegister: bool,
    limitLogin: bool,
    createTime: i64,
};

pub fn handleAddIpForbidden(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const Item = struct {
        ip: []const u8,
        limitRegister: bool = false,
        limitLogin: bool = false,
    };
    const Req = struct {
        forbiddens: []const Item,
    };
    const req = ctx.bindJson(Req) catch |err| return sendFail(ctx, 400, @errorName(err));
    if (!requireAdmin(ctx)) return sendFail(ctx, core.ErrorCode.unauthorized, "admin secret required");
    if (req.forbiddens.len == 0) return sendFail(ctx, 400, "forbiddens is empty");
    for (req.forbiddens) |f| {
        if (f.ip.len == 0) return sendFail(ctx, 400, "ip required");
    }
    var items = std.ArrayList(admin_mod.persistence.IpForbiddenAdd).empty;
    defer items.deinit(core.getAllocator());
    for (req.forbiddens) |f| {
        try items.append(core.getAllocator(), .{
            .ip = f.ip,
            .limit_register = f.limitRegister,
            .limit_login = f.limitLogin,
        });
    }
    admin_mod.persistence.addIpForbiddens(items.items) catch |err| {
        return sendFail(ctx, core.ErrorCode.db_error, @errorName(err));
    };
    return sendOk(ctx, .{});
}

pub fn handleDelIpForbidden(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const Req = struct {
        ips: []const []const u8,
    };
    const req = ctx.bindJson(Req) catch |err| return sendFail(ctx, 400, @errorName(err));
    if (!requireAdmin(ctx)) return sendFail(ctx, core.ErrorCode.unauthorized, "admin secret required");
    admin_mod.persistence.deleteIpForbiddens(req.ips) catch |err| {
        return sendFail(ctx, core.ErrorCode.db_error, @errorName(err));
    };
    return sendOk(ctx, .{});
}

pub fn handleSearchIpForbidden(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const Req = struct {
        keyword: []const u8 = "",
        status: i32 = 0,
        pagination: ?Page = null,
        pageNumber: ?i32 = null,
        showNumber: ?i32 = null,
    };
    const req = ctx.bindJson(Req) catch |err| return sendFail(ctx, 400, @errorName(err));
    if (!requireAdmin(ctx)) return sendFail(ctx, core.ErrorCode.unauthorized, "admin secret required");
    const page = resolvePage(req);
    const rows = admin_mod.persistence.searchIpForbiddens(core.getAllocator(), req.keyword, req.status, page.offset, page.limit) catch |err| {
        return sendFail(ctx, core.ErrorCode.db_error, @errorName(err));
    };
    var items = std.ArrayList(IpForbiddenView).empty;
    defer items.deinit(core.getAllocator());
    for (rows) |r| {
        try items.append(core.getAllocator(), .{
            .ip = r.ip,
            .limitRegister = r.limit_register,
            .limitLogin = r.limit_login,
            .createTime = r.create_time * 1000,
        });
    }
    return sendOk(ctx, .{ .total = admin_mod.persistence.countIpForbiddens(req.keyword, req.status), .forbiddens = items.items });
}

const UserPublicView = struct {
    userID: []const u8,
    nickname: []const u8,
    faceURL: []const u8,
};

const UserIpLimitView = struct {
    userID: []const u8,
    ip: []const u8,
    createTime: i64,
    user: UserPublicView,
};

pub fn handleAddUserIpLimit(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const Item = struct {
        userID: []const u8,
        ip: []const u8,
    };
    const Req = struct {
        limits: []const Item,
    };
    const req = ctx.bindJson(Req) catch |err| return sendFail(ctx, 400, @errorName(err));
    if (!requireAdmin(ctx)) return sendFail(ctx, core.ErrorCode.unauthorized, "admin secret required");
    if (req.limits.len == 0) return sendFail(ctx, 400, "limits is empty");
    var pairs = std.ArrayList(admin_mod.persistence.UserIpPair).empty;
    defer pairs.deinit(core.getAllocator());
    for (req.limits) |it| {
        try pairs.append(core.getAllocator(), .{ .user_id = it.userID, .ip = it.ip });
    }
    admin_mod.persistence.addUserIpLimits(pairs.items) catch |err| {
        return sendFail(ctx, core.ErrorCode.db_error, @errorName(err));
    };
    return sendOk(ctx, .{});
}

pub fn handleDelUserIpLimit(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const Item = struct {
        userID: []const u8,
        ip: []const u8,
    };
    const Req = struct {
        limits: []const Item,
    };
    const req = ctx.bindJson(Req) catch |err| return sendFail(ctx, 400, @errorName(err));
    if (!requireAdmin(ctx)) return sendFail(ctx, core.ErrorCode.unauthorized, "admin secret required");
    var pairs = std.ArrayList(admin_mod.persistence.UserIpPair).empty;
    defer pairs.deinit(core.getAllocator());
    for (req.limits) |it| {
        try pairs.append(core.getAllocator(), .{ .user_id = it.userID, .ip = it.ip });
    }
    admin_mod.persistence.deleteUserIpLimits(pairs.items) catch |err| {
        return sendFail(ctx, core.ErrorCode.db_error, @errorName(err));
    };
    return sendOk(ctx, .{});
}

pub fn handleSearchUserIpLimit(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const Req = struct {
        keyword: []const u8 = "",
        pagination: ?Page = null,
        pageNumber: ?i32 = null,
        showNumber: ?i32 = null,
    };
    const req = ctx.bindJson(Req) catch |err| return sendFail(ctx, 400, @errorName(err));
    if (!requireAdmin(ctx)) return sendFail(ctx, core.ErrorCode.unauthorized, "admin secret required");
    const page = resolvePage(req);
    const rows = admin_mod.persistence.searchUserIpLimits(core.getAllocator(), req.keyword, page.offset, page.limit) catch |err| {
        return sendFail(ctx, core.ErrorCode.db_error, @errorName(err));
    };
    var items = std.ArrayList(UserIpLimitView).empty;
    defer items.deinit(core.getAllocator());
    for (rows) |r| {
        try items.append(core.getAllocator(), .{
            .userID = r.user_id,
            .ip = r.ip,
            .createTime = r.create_time * 1000,
            .user = .{ .userID = r.user_id, .nickname = r.nickname, .faceURL = r.face_url },
        });
    }
    return sendOk(ctx, .{ .total = admin_mod.persistence.countUserIpLimits(req.keyword), .limits = items.items });
}

const InvitationView = struct {
    invitationCode: []const u8,
    createTime: i64,
    usedUserID: []const u8,
    usedUser: ?UserPublicView,
};

pub fn handleAddInvitationCode(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const Req = struct {
        codes: []const []const u8,
    };
    const req = ctx.bindJson(Req) catch |err| return sendFail(ctx, 400, @errorName(err));
    if (!requireAdmin(ctx)) return sendFail(ctx, core.ErrorCode.unauthorized, "admin secret required");
    if (req.codes.len == 0) return sendFail(ctx, 400, "codes is empty");
    admin_mod.persistence.addInvitationCodes(req.codes) catch |err| {
        if (err == error.InvitationCodeExists) return sendFail(ctx, 400, "code existed");
        return sendFail(ctx, core.ErrorCode.db_error, @errorName(err));
    };
    return sendOk(ctx, .{});
}

pub fn handleGenInvitationCode(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const Req = struct {
        len: i32 = 0,
        num: i32 = 0,
        chars: []const u8 = "",
    };
    const req = ctx.bindJson(Req) catch |err| return sendFail(ctx, 400, @errorName(err));
    if (!requireAdmin(ctx)) return sendFail(ctx, core.ErrorCode.unauthorized, "admin secret required");
    if (req.num <= 0 or req.len <= 0) return sendFail(ctx, 400, "num and len must be positive");
    const codes = admin_mod.persistence.genInvitationCodes(core.getAllocator(), @intCast(req.len), @intCast(req.num), req.chars) catch |err| {
        return sendFail(ctx, core.ErrorCode.db_error, @errorName(err));
    };
    defer {
        for (codes) |c| core.getAllocator().free(c);
        core.getAllocator().free(codes);
    }
    return sendOk(ctx, .{});
}

pub fn handleDelInvitationCode(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const Req = struct {
        codes: []const []const u8,
    };
    const req = ctx.bindJson(Req) catch |err| return sendFail(ctx, 400, @errorName(err));
    if (!requireAdmin(ctx)) return sendFail(ctx, core.ErrorCode.unauthorized, "admin secret required");
    admin_mod.persistence.deleteInvitationCodes(req.codes) catch |err| {
        return sendFail(ctx, core.ErrorCode.db_error, @errorName(err));
    };
    return sendOk(ctx, .{});
}

pub fn handleSearchInvitationCode(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const Req = struct {
        status: i32 = 0,
        userIDs: ?[]const []const u8 = null,
        codes: ?[]const []const u8 = null,
        keyword: []const u8 = "",
        pagination: ?Page = null,
        pageNumber: ?i32 = null,
        showNumber: ?i32 = null,
    };
    const req = ctx.bindJson(Req) catch |err| return sendFail(ctx, 400, @errorName(err));
    if (!requireAdmin(ctx)) return sendFail(ctx, core.ErrorCode.unauthorized, "admin secret required");
    const page = resolvePage(req);
    const rows = admin_mod.persistence.searchInvitationCodes(core.getAllocator(), req.keyword, req.status, page.offset, page.limit) catch |err| {
        return sendFail(ctx, core.ErrorCode.db_error, @errorName(err));
    };
    var items = std.ArrayList(InvitationView).empty;
    defer items.deinit(core.getAllocator());
    for (rows) |r| {
        try items.append(core.getAllocator(), .{
            .invitationCode = r.code,
            .createTime = r.create_time * 1000,
            .usedUserID = r.used_user_id,
            .usedUser = if (r.used_user_id.len > 0)
                UserPublicView{ .userID = r.used_user_id, .nickname = r.used_nickname, .faceURL = r.used_face_url }
            else
                null,
        });
    }
    return sendOk(ctx, .{ .total = admin_mod.persistence.countInvitationCodes(req.keyword, req.status), .list = items.items });
}

const AppletView = struct {
    id: []const u8,
    name: []const u8,
    appID: []const u8,
    icon: []const u8,
    url: []const u8,
    md5: []const u8,
    size: i64,
    version: []const u8,
    priority: i32,
    status: i32,
    createTime: i64,
};

fn appletView(r: admin_mod.persistence.AppletRow) AppletView {
    return .{
        .id = r.id,
        .name = r.name,
        .appID = r.app_id,
        .icon = r.icon,
        .url = r.url,
        .md5 = r.md5,
        .size = r.size,
        .version = r.version,
        .priority = r.priority,
        .status = r.status,
        .createTime = r.create_time * 1000,
    };
}

pub fn handleAddApplet(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const Req = struct {
        id: []const u8 = "",
        name: []const u8 = "",
        appID: []const u8 = "",
        icon: []const u8 = "",
        url: []const u8 = "",
        md5: []const u8 = "",
        size: i64 = 0,
        version: []const u8 = "",
        priority: i32 = 0,
        status: i32 = 0,
    };
    const req = ctx.bindJson(Req) catch |err| return sendFail(ctx, 400, @errorName(err));
    if (!requireAdmin(ctx)) return sendFail(ctx, core.ErrorCode.unauthorized, "admin secret required");
    _ = admin_mod.persistence.addApplet(core.getAllocator(), .{
        .id = req.id,
        .name = req.name,
        .app_id = req.appID,
        .icon = req.icon,
        .url = req.url,
        .md5 = req.md5,
        .size = req.size,
        .version = req.version,
        .priority = req.priority,
        .status = req.status,
    }) catch |err| {
        return sendFail(ctx, core.ErrorCode.db_error, @errorName(err));
    };
    return sendOk(ctx, .{});
}

pub fn handleDelApplet(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const Req = struct {
        appletIds: []const []const u8,
    };
    const req = ctx.bindJson(Req) catch |err| return sendFail(ctx, 400, @errorName(err));
    if (!requireAdmin(ctx)) return sendFail(ctx, core.ErrorCode.unauthorized, "admin secret required");
    admin_mod.persistence.deleteApplets(req.appletIds) catch |err| {
        return sendFail(ctx, core.ErrorCode.db_error, @errorName(err));
    };
    return sendOk(ctx, .{});
}

pub fn handleUpdateApplet(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const Req = struct {
        id: []const u8,
        name: ?[]const u8 = null,
        appID: ?[]const u8 = null,
        icon: ?[]const u8 = null,
        url: ?[]const u8 = null,
        md5: ?[]const u8 = null,
        size: ?i64 = null,
        version: ?[]const u8 = null,
        priority: ?i32 = null,
        status: ?i32 = null,
    };
    const req = ctx.bindJson(Req) catch |err| return sendFail(ctx, 400, @errorName(err));
    if (!requireAdmin(ctx)) return sendFail(ctx, core.ErrorCode.unauthorized, "admin secret required");
    const updated = admin_mod.persistence.updateApplet(.{
        .id = req.id,
        .name = req.name,
        .app_id = req.appID,
        .icon = req.icon,
        .url = req.url,
        .md5 = req.md5,
        .size = req.size,
        .version = req.version,
        .priority = req.priority,
        .status = req.status,
    }) catch |err| {
        return sendFail(ctx, core.ErrorCode.db_error, @errorName(err));
    };
    if (!updated) return sendFail(ctx, 404, "applet not found");
    return sendOk(ctx, .{});
}

pub fn handleSearchApplet(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const Req = struct {
        keyword: []const u8 = "",
        pagination: ?Page = null,
        pageNumber: ?i32 = null,
        showNumber: ?i32 = null,
    };
    const req = ctx.bindJson(Req) catch |err| return sendFail(ctx, 400, @errorName(err));
    if (!requireAdmin(ctx)) return sendFail(ctx, core.ErrorCode.unauthorized, "admin secret required");
    const page = resolvePage(req);
    const rows = admin_mod.persistence.searchApplets(core.getAllocator(), req.keyword, page.offset, page.limit) catch |err| {
        return sendFail(ctx, core.ErrorCode.db_error, @errorName(err));
    };
    var items = std.ArrayList(AppletView).empty;
    defer items.deinit(core.getAllocator());
    for (rows) |r| try items.append(core.getAllocator(), appletView(r));
    return sendOk(ctx, .{ .total = admin_mod.persistence.countApplets(req.keyword), .applets = items.items });
}

pub fn handleFindDefaultUser(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    if (!requireAdmin(ctx)) return sendFail(ctx, core.ErrorCode.unauthorized, "admin secret required");
    const rows = admin_mod.persistence.listDefaultUsers(core.getAllocator(), "", 0, 1_000_000) catch |err| {
        return sendFail(ctx, core.ErrorCode.db_error, @errorName(err));
    };
    var ids = std.ArrayList([]const u8).empty;
    defer ids.deinit(core.getAllocator());
    for (rows) |r| try ids.append(core.getAllocator(), r.id);
    return sendOk(ctx, .{ .userIDs = ids.items });
}

pub fn handleFindDefaultGroup(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    if (!requireAdmin(ctx)) return sendFail(ctx, core.ErrorCode.unauthorized, "admin secret required");
    const rows = admin_mod.persistence.listDefaultGroups(core.getAllocator(), "", 0, 1_000_000) catch |err| {
        return sendFail(ctx, core.ErrorCode.db_error, @errorName(err));
    };
    var ids = std.ArrayList([]const u8).empty;
    defer ids.deinit(core.getAllocator());
    for (rows) |r| try ids.append(core.getAllocator(), r.id);
    return sendOk(ctx, .{ .groupIDs = ids.items });
}

pub fn handleLatestVersion(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const Req = struct {
        platform: []const u8 = "",
        version: []const u8 = "",
    };
    const req = ctx.bindJson(Req) catch |err| return sendFail(ctx, 400, @errorName(err));
    if (!requireAdmin(ctx)) return sendFail(ctx, core.ErrorCode.unauthorized, "admin secret required");
    const latest = admin_mod.persistence.latestAppVersion(req.platform);
    if (latest) |v| {
        return sendOk(ctx, .{
            .version = AppVersionView{
                .id = v.id,
                .platform = v.platform,
                .version = v.version_str,
                .url = v.url,
                .text = v.description,
                .force = v.is_force,
                .latest = v.is_latest,
                .hot = v.is_hot,
                .createTime = v.create_time * 1000,
            },
        });
    }
    return sendOk(ctx, .{ .version = null });
}

pub fn handleSetClientConfig(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    // Raw-parse the envelope: bindJson's deep copy cannot handle a
    // free-form ObjectMap field (hash-map internals), so walk Value.
    var parsed = std.json.parseFromSlice(std.json.Value, core.getAllocator(), ctx.body orelse return sendFail(ctx, 400, "empty body"), .{}) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    defer parsed.deinit();
    if (!requireAdmin(ctx)) return sendFail(ctx, core.ErrorCode.unauthorized, "admin secret required");
    if (parsed.value != .object) return sendFail(ctx, 400, "object body required");
    const config = parsed.value.object.get("config") orelse return sendFail(ctx, 400, "config required");
    if (config != .object) return sendFail(ctx, 400, "config must be an object");
    var entries = std.ArrayList(admin_mod.persistence.KvRow).empty;
    defer entries.deinit(core.getAllocator());
    var it = config.object.iterator();
    while (it.next()) |kv| {
        if (kv.value_ptr.* != .string) return sendFail(ctx, 400, "config values must be strings");
        try entries.append(core.getAllocator(), .{ .key = kv.key_ptr.*, .value = kv.value_ptr.*.string });
    }
    admin_mod.persistence.setClientConfigs(entries.items) catch |err| {
        return sendFail(ctx, core.ErrorCode.db_error, @errorName(err));
    };
    return sendOk(ctx, .{});
}

pub fn handleDelClientConfig(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const Req = struct {
        keys: []const []const u8,
    };
    const req = ctx.bindJson(Req) catch |err| return sendFail(ctx, 400, @errorName(err));
    if (!requireAdmin(ctx)) return sendFail(ctx, core.ErrorCode.unauthorized, "admin secret required");
    admin_mod.persistence.deleteClientConfigs(req.keys) catch |err| {
        return sendFail(ctx, core.ErrorCode.db_error, @errorName(err));
    };
    return sendOk(ctx, .{});
}

fn dayCountMap(allocator: std.mem.Allocator, days: []admin_mod.persistence.DayCountRow) !std.json.ObjectMap {
    var map = try std.json.ObjectMap.init(allocator, &.{}, &.{});
    errdefer map.deinit(allocator);
    for (days) |d| {
        try map.put(allocator, d.day, .{ .integer = d.count });
    }
    return map;
}

pub fn handleNewUserCount(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const Req = struct {
        start: i64 = 0,
        end: i64 = 0,
    };
    const req = ctx.bindJson(Req) catch |err| return sendFail(ctx, 400, @errorName(err));
    if (!requireAdmin(ctx)) return sendFail(ctx, core.ErrorCode.unauthorized, "admin secret required");
    if (req.start > req.end and req.end != 0) return sendFail(ctx, 400, "start > end");
    const end_ms = if (req.end == 0) core.unixNowMillis() else req.end;
    const res = admin_mod.persistence.newUserCountRange(core.getAllocator(), req.start, end_ms) catch |err| {
        return sendFail(ctx, core.ErrorCode.db_error, @errorName(err));
    };
    return sendOk(ctx, .{
        .total = res.total,
        .date_count = std.json.Value{ .object = try dayCountMap(core.getAllocator(), res.days) },
    });
}

pub fn handleLoginUserCount(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const Req = struct {
        start: i64 = 0,
        end: i64 = 0,
    };
    const req = ctx.bindJson(Req) catch |err| return sendFail(ctx, 400, @errorName(err));
    if (!requireAdmin(ctx)) return sendFail(ctx, core.ErrorCode.unauthorized, "admin secret required");
    if (req.start > req.end and req.end != 0) return sendFail(ctx, 400, "start > end");
    const end_ms = if (req.end == 0) core.unixNowMillis() else req.end;
    const res = admin_mod.persistence.loginUserCountRange(core.getAllocator(), req.start, end_ms) catch |err| {
        return sendFail(ctx, core.ErrorCode.db_error, @errorName(err));
    };
    const total_users = @as(i64, @intCast(user_mod.userCount()));
    return sendOk(ctx, .{
        .loginCount = res.total,
        .unloginCount = @max(total_users - res.total, 0),
        .count = std.json.Value{ .object = try dayCountMap(core.getAllocator(), res.days) },
    });
}

// ============================================================
// Phase 119: multi-admin accounts (/account/add_admin etc.)
// Super-admin gate mirrors Go CheckSuperAdmin (level == 100; the
// seeded root admin). Passwords are stored PBKDF2 (or verbatim for
// 32-char MD5 panel submissions, same convention as org add).
// ============================================================

fn requireSuperAdmin(ctx: *http.Context) bool {
    const caller = requireAdminCaller(ctx) orelse return false;
    return admin_mod.persistence.isSuperAdmin(caller);
}

fn isHex32(s: []const u8) bool {
    if (s.len != 32) return false;
    for (s) |c| {
        if (!std.ascii.isHex(c)) return false;
    }
    return true;
}

/// Store a panel-supplied password on the users row and return the stored
/// hash for the admin_accounts mirror: 32-char MD5 digests verbatim
/// (panel convention, same as org add), anything else PBKDF2-hashed then
/// written through updatePassword.
fn storeUserPassword(user_id: []const u8, password: []const u8) ![]const u8 {
    if (isHex32(password)) {
        _ = user_mod.updatePassword(user_id, password);
        return password;
    }
    var enc = zmodu.security.PasswordEncoder.init(core.getGlobalAllocator(), core.getIo());
    const hash = try enc.encode(password);
    defer core.getGlobalAllocator().free(hash);
    _ = user_mod.updatePassword(user_id, hash);
    const user = user_mod.getUser(user_id) catch null;
    return if (user) |u| u.password_hash else password;
}

pub fn handleAddAdminAccount(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const Req = struct {
        account: []const u8,
        password: []const u8,
        faceURL: []const u8 = "",
        nickname: []const u8 = "",
    };
    const req = ctx.bindJson(Req) catch |err| return sendFail(ctx, 400, @errorName(err));
    if (!requireSuperAdmin(ctx)) return sendFail(ctx, core.ErrorCode.unauthorized, "super admin required");
    if (req.account.len == 0) return sendFail(ctx, 400, "account required");
    if (req.password.len < 6) return sendFail(ctx, 400, "password too short");
    if (admin_mod.persistence.getAdminByAccount(req.account) != null) {
        return sendFail(ctx, 400, "the account is registered");
    }
    const user_id = try user_model.generateUserID(core.getAllocator());
    defer core.getAllocator().free(user_id);
    const nickname = if (req.nickname.len > 0) req.nickname else req.account;
    const created = user_mod.createUser(.{
        .user_id = user_id,
        .nickname = nickname,
        .face_url = req.faceURL,
        .gender = 1,
        .area_code = "",
        .telephone = "",
        .password = req.password,
    }) catch |err| {
        return sendFail(ctx, core.ErrorCode.db_error, @errorName(err));
    };
    errdefer _ = user_mod.deleteUser(created.user_id);
    const stored_hash = try storeUserPassword(created.user_id, req.password);
    admin_mod.persistence.setUserManagerLevel(created.user_id, 1) catch |err| {
        return sendFail(ctx, core.ErrorCode.db_error, @errorName(err));
    };
    admin_mod.persistence.addAdminAccount(created.user_id, req.account, stored_hash, nickname, req.faceURL, 80) catch |err| {
        return sendFail(ctx, core.ErrorCode.db_error, @errorName(err));
    };
    return sendOk(ctx, .{});
}

pub fn handleDelAdminAccount(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const Req = struct {
        userIDs: []const []const u8,
    };
    const req = ctx.bindJson(Req) catch |err| return sendFail(ctx, 400, @errorName(err));
    if (!requireSuperAdmin(ctx)) return sendFail(ctx, core.ErrorCode.unauthorized, "super admin required");
    for (req.userIDs, 0..) |uid, i| {
        for (req.userIDs[i + 1 ..]) |other| {
            if (std.mem.eql(u8, uid, other)) return sendFail(ctx, 400, "user ids is duplicate");
        }
    }
    for (req.userIDs) |uid| {
        if (admin_mod.persistence.getAdminByUserId(uid)) |row| {
            if (row.level == 100) {
                const msg = try std.fmt.allocPrint(core.getAllocator(), "{s} is superAdminID", .{uid});
                defer core.getAllocator().free(msg);
                return sendFail(ctx, core.ErrorCode.forbidden, msg);
            }
        }
    }
    admin_mod.persistence.deleteAdminAccounts(req.userIDs) catch |err| {
        return sendFail(ctx, core.ErrorCode.db_error, @errorName(err));
    };
    return sendOk(ctx, .{});
}

const AdminInfoView = struct {
    account: []const u8,
    password: []const u8 = "",
    faceURL: []const u8,
    nickname: []const u8,
    userID: []const u8,
    level: i32,
    createTime: i64,
};

fn adminInfoView(row: admin_mod.persistence.AdminRow) AdminInfoView {
    // NOTE(deviation): Go's GetAdminInfoResp carries the stored password;
    // zim never returns credential material — the field stays empty.
    return .{
        .account = row.account,
        .faceURL = row.face_url,
        .nickname = row.nickname,
        .userID = row.user_id,
        .level = row.level,
        .createTime = row.create_time * 1000,
    };
}

pub fn handleSearchAdminAccount(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const Req = struct {
        pagination: ?Page = null,
        pageNumber: ?i32 = null,
        showNumber: ?i32 = null,
    };
    const req = ctx.bindJson(Req) catch |err| return sendFail(ctx, 400, @errorName(err));
    if (!requireSuperAdmin(ctx)) return sendFail(ctx, core.ErrorCode.unauthorized, "super admin required");
    const page = resolvePage(req);
    const rows = admin_mod.persistence.searchAdminAccounts(core.getAllocator(), page.offset, page.limit) catch |err| {
        return sendFail(ctx, core.ErrorCode.db_error, @errorName(err));
    };
    var items = std.ArrayList(AdminInfoView).empty;
    defer items.deinit(core.getAllocator());
    for (rows) |r| try items.append(core.getAllocator(), adminInfoView(r));
    return sendOk(ctx, .{ .total = admin_mod.persistence.countAdminAccounts(), .adminAccounts = items.items });
}

pub fn handleAdminInfo(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const caller = requireAdminCaller(ctx) orelse return sendFail(ctx, core.ErrorCode.unauthorized, "admin secret required");
    if (admin_mod.persistence.getAdminByUserId(caller)) |row| {
        return sendOk(ctx, adminInfoView(row));
    }
    // Legacy seeded admin before its mirror row existed.
    const user = user_mod.getUser(caller) catch null;
    if (user == null) return sendFail(ctx, 404, "admin not found");
    return sendOk(ctx, AdminInfoView{
        .account = caller,
        .faceURL = user.?.face_url,
        .nickname = user.?.nickname,
        .userID = caller,
        .level = 100,
        .createTime = user.?.create_time * 1000,
    });
}

pub fn handleAdminUpdateInfo(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const Req = struct {
        account: ?[]const u8 = null,
        password: ?[]const u8 = null,
        faceURL: ?[]const u8 = null,
        nickname: ?[]const u8 = null,
        level: ?i32 = null,
    };
    const req = ctx.bindJson(Req) catch |err| return sendFail(ctx, 400, @errorName(err));
    const caller = requireAdminCaller(ctx) orelse return sendFail(ctx, core.ErrorCode.unauthorized, "admin secret required");
    if (req.level != null and !admin_mod.persistence.isSuperAdmin(caller)) {
        return sendFail(ctx, core.ErrorCode.forbidden, "only super admin may change level");
    }
    var new_hash: ?[]const u8 = null;
    if (req.password) |pw| {
        if (pw.len < 6) return sendFail(ctx, 400, "password too short");
        new_hash = try storeUserPassword(caller, pw);
    }
    const updated = admin_mod.persistence.updateAdminAccount(caller, .{
        .account = req.account,
        .password_hash = new_hash,
        .face_url = req.faceURL,
        .nickname = req.nickname,
        .level = req.level,
    }) catch |err| {
        return sendFail(ctx, core.ErrorCode.db_error, @errorName(err));
    };
    if (!updated) return sendFail(ctx, 404, "admin not found");
    if (req.nickname != null or req.faceURL != null) {
        _ = user_mod.updateUser(caller, .{
            .nickname = req.nickname,
            .face_url = req.faceURL,
        }) catch {};
    }
    if (req.level) |lvl| {
        admin_mod.persistence.setUserManagerLevel(caller, if (lvl >= 80) 1 else 0) catch {};
    }
    const row = admin_mod.persistence.getAdminByUserId(caller) orelse return sendFail(ctx, 404, "admin not found");
    return sendOk(ctx, .{
        .userID = row.user_id,
        .nickname = row.nickname,
        .faceURL = row.face_url,
    });
}

pub fn handleChangeAdminPassword(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const Req = struct {
        userID: []const u8,
        currentPassword: []const u8,
        newPassword: []const u8,
    };
    const req = ctx.bindJson(Req) catch |err| return sendFail(ctx, 400, @errorName(err));
    if (!requireAdmin(ctx)) return sendFail(ctx, core.ErrorCode.unauthorized, "admin secret required");
    if (req.newPassword.len < 6) return sendFail(ctx, 400, "new password too short");
    if (admin_mod.persistence.getAdminByUserId(req.userID) == null and !std.mem.eql(u8, req.userID, "admin")) {
        return sendFail(ctx, 404, "admin not found");
    }
    if (!user_mod.verifyPassword(req.userID, req.currentPassword)) {
        return sendFail(ctx, 400, "password error");
    }
    const hash = try storeUserPassword(req.userID, req.newPassword);
    admin_mod.persistence.changeAdminPasswordHash(req.userID, hash) catch |err| {
        return sendFail(ctx, core.ErrorCode.db_error, @errorName(err));
    };
    return sendOk(ctx, .{});
}

pub fn handleAddUserAccount(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    // Chat admin /account/add_user: provision an IM user from the panel
    // (RegisterUserInfo shape). Response is an empty success envelope.
    const UserInfo = struct {
        userID: ?[]const u8 = null,
        nickname: []const u8 = "",
        faceURL: ?[]const u8 = null,
        birth: i64 = 0,
        gender: i16 = 1,
        areaCode: ?[]const u8 = null,
        phoneNumber: ?[]const u8 = null,
        email: ?[]const u8 = null,
        account: ?[]const u8 = null,
        password: []const u8,
    };
    const Req = struct {
        ip: []const u8 = "",
        deviceID: []const u8 = "",
        platform: i32 = 1,
        user: UserInfo,
    };
    const req = ctx.bindJson(Req) catch |err| return sendFail(ctx, 400, @errorName(err));
    if (!requireAdmin(ctx)) return sendFail(ctx, core.ErrorCode.unauthorized, "admin secret required");
    if (req.user.password.len < 6) return sendFail(ctx, 400, "password too short");

    const user_id = req.user.userID orelse req.user.account orelse req.user.phoneNumber orelse req.user.email orelse blk: {
        var bytes: [16]u8 = undefined;
        core.secureRandomBytes(&bytes);
        break :blk try std.fmt.allocPrint(core.getAllocator(), "user_{x}", .{std.mem.readInt(u128, &bytes, .big)});
    };
    defer if (req.user.userID == null and req.user.account == null and req.user.phoneNumber == null and req.user.email == null)
        core.getAllocator().free(user_id);

    const created = user_mod.createUser(.{
        .user_id = user_id,
        .nickname = req.user.nickname,
        .face_url = req.user.faceURL orelse "",
        .gender = req.user.gender,
        .area_code = req.user.areaCode orelse "",
        .telephone = req.user.phoneNumber orelse "",
        .password = req.user.password,
    }) catch |err| {
        return sendFail(ctx, core.ErrorCode.db_error, @errorName(err));
    };
    if (isHex32(req.user.password)) {
        _ = user_mod.updatePassword(created.user_id, req.user.password);
    }
    return sendOk(ctx, null);
}
