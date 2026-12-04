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
/// [jwt] secret — the operator already holds it, and rotating the secret
/// rotates the admin password on next restart).
///
/// Refuses to create a known-credential administrator when the deployment
/// still uses a weak/default JWT secret.
pub fn ensureAdminSeed() !void {
    const cfg = config_mod.getConfig();
    if (cfg.jwt.secret.len == 0) return;
    if (config_mod.isWeakJwtSecret(cfg.jwt.secret)) {
        core.logWarn("[Admin] weak JWT secret — admin account seeding disabled", .{});
        return;
    }
    var enc = zmodu.security.PasswordEncoder.init(core.getGlobalAllocator(), core.getIo());
    const hash = enc.encode(cfg.jwt.secret) catch return;
    defer core.getGlobalAllocator().free(hash);
    try persistence.ensureAdminUser("admin", hash);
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
