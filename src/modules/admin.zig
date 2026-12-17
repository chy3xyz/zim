const std = @import("std");
const core = @import("core");
const zmodu = @import("zmodu");
const config_mod = @import("config.zig");

pub const persistence = @import("admin/persistence.zig");

pub const info = zmodu.api.Module{
    .name = "admin",
    .description = "Admin surface: registration toggle, user blocks, app versions, onboarding defaults, notification accounts (Go open-im-chat aligned)",
    .dependencies = &.{ "config", "db_postgres" },
};

pub fn init() !void {
    // Seeding needs the zent pool, which is initialized after app.start().
    // main.zig calls ensureAdminSeed() explicitly at that point.
    std.log.info("AdminModule initialized", .{});
}

/// Seed/promote the built-in admin account (user_id `admin`, password =
/// effective admin secret — `[admin] secret` when set, otherwise the legacy
/// `[jwt] secret`). Rotating the credential rotates the admin password on the
/// next restart.
///
/// Refuses to create a known-credential administrator when the deployment
/// still uses a weak/default admin secret.
pub fn ensureAdminSeed() !void {
    const cfg = config_mod.getConfig();
    const admin_secret = config_mod.effectiveAdminSecret(cfg);
    if (admin_secret.len == 0) return;
    if (config_mod.isWeakJwtSecret(admin_secret)) {
        core.logWarn("[Admin] weak admin secret — admin account seeding disabled", .{});
        return;
    }
    var enc = zmodu.security.PasswordEncoder.init(core.getGlobalAllocator(), core.getIo());
    const hash = enc.encode(admin_secret) catch return;
    defer core.getGlobalAllocator().free(hash);
    try persistence.ensureAdminUser("admin", hash);
    // Mirror into admin_accounts (level 100 super admin) so the
    // /account/* multi-admin surface sees the seeded root account.
    persistence.ensureSuperAdminAccount("admin", "admin", hash) catch |err| {
        core.logJson(.{ .event = "admin_super_seed_failed", .module = "admin", .level = "warn", .err = @errorName(err) });
    };
    core.logInfo("[Admin] admin account seeded/updated", .{});
}

pub fn deinit() void {
    std.log.info("AdminModule deinitialized", .{});
}

pub fn isBlocked(user_id: []const u8) bool {
    return persistence.isBlocked(user_id);
}

pub fn getAllowRegister() bool {
    return persistence.getAllowRegister();
}

pub fn isIpRegisterForbidden(ip: []const u8) bool {
    return persistence.isIpRegisterForbidden(ip);
}

pub fn isIpLoginForbidden(ip: []const u8) bool {
    return persistence.isIpLoginForbidden(ip);
}

pub fn isUserIpLimited(user_id: []const u8, ip: []const u8) bool {
    return persistence.isUserIpLimited(user_id, ip);
}

pub fn needInvitationCodeRegister() bool {
    return persistence.needInvitationCodeRegister();
}

pub fn checkInvitationCodeUsable(code: []const u8) bool {
    return persistence.checkInvitationCodeUsable(code);
}

pub fn useInvitationCode(code: []const u8, user_id: []const u8) bool {
    return persistence.useInvitationCode(code, user_id);
}
