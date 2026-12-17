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
    const LoginReq = struct {
        adminUserID: []const u8,
        secret: []const u8,
    };
    const req = ctx.bindJson(LoginReq) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    if (!requireAdmin(ctx)) return sendFail(ctx, core.ErrorCode.unauthorized, "admin secret required");
    const token_info = auth_mod.loginWithPassword(req.adminUserID, req.secret, 1) catch |err| {
        return sendFail(ctx, core.ErrorCode.unauthorized, @errorName(err));
    };
    return sendOk(ctx, .{
        .imToken = token_info.token,
        .userID = token_info.user_id,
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

pub fn handleAdminUpdateUser(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const Req = struct {
        userID: []const u8,
        nickname: ?[]const u8 = null,
        faceURL: ?[]const u8 = null,
        gender: ?i16 = null,
        birth: ?i64 = null,
        areaCode: ?[]const u8 = null,
        telephone: ?[]const u8 = null,
        ex: ?[]const u8 = null,
        globalRecvMsgOpt: ?i16 = null,
    };
    const req = ctx.bindJson(Req) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    if (!requireAdmin(ctx)) return sendFail(ctx, core.ErrorCode.unauthorized, "admin secret required");
    const user = user_mod.updateUser(req.userID, .{
        .nickname = req.nickname,
        .face_url = req.faceURL,
        .gender = req.gender,
        .birth = req.birth,
        .area_code = req.areaCode,
        .telephone = req.telephone,
        .ex = req.ex,
        .global_recv_msg_opt = req.globalRecvMsgOpt,
    }) catch |err| {
        return sendFail(ctx, core.ErrorCode.db_error, @errorName(err));
    };
    if (user == null) return sendFail(ctx, 404, "user not found");
    return sendOk(ctx, dto.userToJson(user.?));
}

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
