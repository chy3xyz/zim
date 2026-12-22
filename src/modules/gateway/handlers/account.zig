// Domain handlers split from gateway/handlers.zig.
// Handler bodies are verbatim copies; routes live in ../handlers.zig.
// File: account.zig

const std = @import("std");
const core = @import("core");
const zmodu = @import("zmodu");
const http = zmodu.http;
const auth_mod = @import("../../auth/api.zig");
const admin_mod = @import("../../admin/service.zig");
const config_mod = @import("../../config/api.zig");
const user_mod = @import("../../user/api.zig");
const dto = @import("../dto.zig");
const GatewayRoutes = @import("../handlers.zig").GatewayRoutes;
const helpers = @import("helpers.zig");
const sendOk = helpers.sendOk;
const sendFail = helpers.sendFail;
const getBearerToken = helpers.getBearerToken;

/// Per-IP rate limit for credential endpoints (Phase 122, roadmap M-4):
/// `[auth] ip_rate_limit` requests per `ip_rate_window_seconds` per client
/// IP, shared across register / code send / code verify / password reset.
/// Unknown IPs and limit == 0 pass through.
fn allowAuthIpAttempt(ctx: *http.Context) bool {
    const cfg = config_mod.getConfig().auth;
    if (cfg.ip_rate_limit == 0) return true;
    const ip = helpers.clientIp(ctx);
    if (ip.len == 0 or std.mem.eql(u8, ip, "unknown")) return true;
    const window_ms: i64 = @intCast(@as(u64, cfg.ip_rate_window_seconds) * 1000);
    return auth_mod.service.allowIpAuthAttempt(ip, cfg.ip_rate_limit, window_ms);
}

pub fn handleAccountInfo(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const token = getBearerToken(ctx) orelse return sendFail(ctx, 401, "Unauthorized");
    const token_info = auth_mod.parseToken(token) catch |err| {
        return sendFail(ctx, core.ErrorCode.internal_error, @errorName(err));
    };
    const user = user_mod.getUser(token_info.user_id) catch |err| {
        return sendFail(ctx, core.ErrorCode.internal_error, @errorName(err));
    };
    if (user == null) return sendFail(ctx, 404, "Not Found");
    return sendOk(ctx, dto.userToJson(user.?));
}

pub fn handleAccountUpdate(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const UpdateReq = struct {
        userID: []const u8,
        nickname: ?[]const u8 = null,
        faceURL: ?[]const u8 = null,
        gender: ?i16 = null,
        birth: ?i64 = null,
        areaCode: ?[]const u8 = null,
        telephone: ?[]const u8 = null,
        ex: ?[]const u8 = null,
        password: ?[]const u8 = null,
    };
    const req = ctx.bindJson(UpdateReq) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    try helpers.ensureRequestUser(ctx, req.userID);

    if (req.password) |new_password| {
        if (new_password.len < 6) return sendFail(ctx, 400, "new password too short");
        _ = auth_mod.resetPassword(req.userID, new_password) catch |err| {
            return sendFail(ctx, core.ErrorCode.change_password, @errorName(err));
        };
    }

    const user = user_mod.updateUser(req.userID, .{
        .nickname = req.nickname,
        .face_url = req.faceURL,
        .gender = req.gender,
        .birth = req.birth,
        .area_code = req.areaCode,
        .telephone = req.telephone,
        .ex = req.ex,
    }) catch |err| {
        return sendFail(ctx, core.ErrorCode.update_user_info, @errorName(err));
    };
    if (user == null) return sendFail(ctx, 404, "Not Found");
    return sendOk(ctx, dto.userToJson(user.?));
}

pub fn handleAccountLogin(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const LoginReq = struct {
        areaCode: ?[]const u8 = null,
        account: ?[]const u8 = null,
        phoneNumber: ?[]const u8 = null,
        email: ?[]const u8 = null,
        password: []const u8,
        platform: i32 = 1, // default like RegisterReq; some SDKs omit it
        verifyCode: ?[]const u8 = null,
    };
    const req = ctx.bindJson(LoginReq) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    if (req.password.len < 6) return sendFail(ctx, 400, "password too short");
    const user_id = req.account orelse req.phoneNumber orelse req.email orelse return sendFail(ctx, 400, "Missing user identifier");
    // Admin block (Phase 89): banned accounts cannot log in.
    if (admin_mod.isBlocked(user_id)) return sendFail(ctx, core.ErrorCode.forbidden, "account blocked");
    // IP-level login gates (Phase 118, Go CheckLoginForbidden parity):
    // forbidden IPs, plus the per-user allowlist once limits exist.
    const client_ip = helpers.clientIp(ctx);
    if (!std.mem.eql(u8, client_ip, "unknown")) {
        if (admin_mod.isIpLoginForbidden(client_ip)) return sendFail(ctx, core.ErrorCode.forbidden, "ip forbidden");
        if (admin_mod.isUserIpLimited(user_id, client_ip)) return sendFail(ctx, core.ErrorCode.forbidden, "user ip forbidden");
    }
    const token_info = auth_mod.loginWithPassword(user_id, req.password, req.platform) catch |err| {
        return sendFail(ctx, core.ErrorCode.internal_error, @errorName(err));
    };
    return sendOk(ctx, .{
        .imToken = token_info.token,
        .chatToken = token_info.token,
        .userID = token_info.user_id,
    });
}

pub fn handleAccountRegister(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    if (!allowAuthIpAttempt(ctx)) return sendFail(ctx, core.ErrorCode.rate_limited, "too many requests");
    const RegisterReq = struct {
        deviceID: ?[]const u8 = null,
        verifyCode: ?[]const u8 = null,
        platform: i32 = 1,
        invitationCode: ?[]const u8 = null,
        autoLogin: bool = true,
        user: struct {
            nickname: []const u8,
            faceURL: ?[]const u8 = null,
            birth: i64 = 0,
            gender: i16 = 1,
            email: ?[]const u8 = null,
            areaCode: ?[]const u8 = null,
            phoneNumber: ?[]const u8 = null,
            account: ?[]const u8 = null,
            password: []const u8,
        },
    };
    const req = ctx.bindJson(RegisterReq) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    if (req.user.nickname.len == 0) return sendFail(ctx, 400, "nickname required");
    if (req.user.password.len < 6) return sendFail(ctx, 400, "password too short");
    // Admin registration toggle (Phase 89): /user/allow_register PUT flips it.
    if (!admin_mod.getAllowRegister()) return sendFail(ctx, core.ErrorCode.forbidden, "registration is disabled");
    // IP registration ban (Phase 118, Go CheckRegisterForbidden parity).
    const client_ip = helpers.clientIp(ctx);
    if (!std.mem.eql(u8, client_ip, "unknown") and admin_mod.isIpRegisterForbidden(client_ip)) {
        return sendFail(ctx, core.ErrorCode.forbidden, "ip forbidden");
    }
    // Invitation-code gate: required only when the client config turns it
    // on (needInvitationCodeRegister); consumed after successful register.
    var invitation_code: ?[]const u8 = null;
    if (admin_mod.needInvitationCodeRegister()) {
        const code = req.invitationCode orelse return sendFail(ctx, core.ErrorCode.forbidden, "invitation code required");
        if (!admin_mod.checkInvitationCodeUsable(code)) {
            return sendFail(ctx, core.ErrorCode.forbidden, "invitation code invalid or used");
        }
        invitation_code = code;
    }
    if (req.user.phoneNumber != null or req.user.email != null) {
        const code = req.verifyCode orelse return sendFail(ctx, 400, "verification code required");
        if (!auth_mod.verifyCode(req.user.phoneNumber, req.user.email, req.user.areaCode, code)) {
            return sendFail(ctx, core.ErrorCode.send_verification_code, "invalid or expired verification code");
        }
    }
    const user_id = req.user.account orelse req.user.phoneNumber orelse req.user.email orelse blk: {
        var bytes: [16]u8 = undefined;
        core.secureRandomBytes(&bytes);
        break :blk try std.fmt.allocPrint(core.getAllocator(), "user_{x}", .{std.mem.readInt(u128, &bytes, .big)});
    };
    defer if (req.user.account == null and req.user.phoneNumber == null and req.user.email == null) core.getAllocator().free(user_id);

    const user = user_mod.createUser(user_mod.UserCreateInput{
        .user_id = user_id,
        .nickname = req.user.nickname,
        .face_url = req.user.faceURL,
        .gender = req.user.gender,
        .area_code = req.user.areaCode orelse "",
        .telephone = req.user.phoneNumber orelse "",
        .password = req.user.password,
    }) catch |err| {
        return sendFail(ctx, core.ErrorCode.internal_error, @errorName(err));
    };
    const token_info = auth_mod.login(.{ .user_id = user.user_id, .platform_id = req.platform }) catch |err| {
        return sendFail(ctx, core.ErrorCode.internal_error, @errorName(err));
    };
    if (invitation_code) |code| {
        _ = admin_mod.useInvitationCode(code, user.user_id);
    }
    return sendOk(ctx, .{
        .imToken = token_info.token,
        .chatToken = token_info.token,
        .userID = token_info.user_id,
    });
}

pub fn handleChangePassword(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const ChangePwdReq = struct {
        userID: []const u8,
        currentPassword: []const u8,
        newPassword: []const u8,
    };
    const req = ctx.bindJson(ChangePwdReq) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    try helpers.ensureRequestUser(ctx, req.userID);
    if (req.newPassword.len < 6) return sendFail(ctx, 400, "new password too short");
    const success = auth_mod.changePassword(req.userID, req.currentPassword, req.newPassword) catch |err| {
        return sendFail(ctx, core.ErrorCode.change_password, @errorName(err));
    };
    return sendOk(ctx, .{ .success = success });
}

pub fn handleResetPassword(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    if (!allowAuthIpAttempt(ctx)) return sendFail(ctx, core.ErrorCode.rate_limited, "too many requests");
    const ResetPwdReq = struct {
        userID: []const u8,
        currentPassword: []const u8,
        newPassword: []const u8,
    };
    const req = ctx.bindJson(ResetPwdReq) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    // Password reset is an authenticated self-service operation. Requiring the
    // current password prevents a stolen token from silently taking ownership.
    try helpers.ensureRequestUser(ctx, req.userID);
    if (req.newPassword.len < 6) return sendFail(ctx, 400, "new password too short");
    const success = auth_mod.changePassword(req.userID, req.currentPassword, req.newPassword) catch |err| {
        return sendFail(ctx, core.ErrorCode.reset_password, @errorName(err));
    };
    return sendOk(ctx, .{ .success = success });
}

pub fn handleSendVerificationCode(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    if (!allowAuthIpAttempt(ctx)) return sendFail(ctx, core.ErrorCode.rate_limited, "too many requests");
    const SendCodeReq = struct {
        phoneNumber: ?[]const u8 = null,
        email: ?[]const u8 = null,
        areaCode: ?[]const u8 = null,
    };
    const req = ctx.bindJson(SendCodeReq) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    const code = auth_mod.sendVerificationCode(req.phoneNumber, req.email, req.areaCode) catch |err| {
        return sendFail(ctx, core.ErrorCode.send_verification_code, @errorName(err));
    };
    const auth_cfg = config_mod.getConfig().auth;
    if (auth_cfg.expose_verification_code) {
        return sendOk(ctx, .{ .success = true, .code = code });
    }
    // Production never leaks the code over HTTP. Deliver it through the
    // configured SMS/email gateway; discard on failure so a stale code cannot
    // become usable after a misleading success/failure sequence.
    if (auth_cfg.code_delivery_url.len == 0) {
        auth_mod.discardVerificationCode(req.phoneNumber, req.email, req.areaCode);
        return sendFail(ctx, core.ErrorCode.send_verification_code, "verification delivery not configured");
    }
    auth_mod.deliverVerificationCode(code, req.phoneNumber, req.email, req.areaCode) catch |err| {
        auth_mod.discardVerificationCode(req.phoneNumber, req.email, req.areaCode);
        return sendFail(ctx, core.ErrorCode.send_verification_code, @errorName(err));
    };
    return sendOk(ctx, .{ .success = true });
}

pub fn handleVerifyCode(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    if (!allowAuthIpAttempt(ctx)) return sendFail(ctx, core.ErrorCode.rate_limited, "too many requests");
    const VerifyCodeReq = struct {
        phoneNumber: ?[]const u8 = null,
        email: ?[]const u8 = null,
        areaCode: ?[]const u8 = null,
        verifyCode: []const u8,
    };
    const req = ctx.bindJson(VerifyCodeReq) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    // areaCode must match the send call: the stored target key is
    // `"{areaCode}:{phone}"`.
    const valid = auth_mod.verifyCode(req.phoneNumber, req.email, req.areaCode, req.verifyCode);
    return sendOk(ctx, .{ .valid = valid });
}
