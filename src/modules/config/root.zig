const std = @import("std");
const core = @import("core");
const zmodu = @import("zmodu");
const service = @import("service.zig");
const model = @import("model.zig");

pub const info = zmodu.api.Module{
    .name = "config",
    .description = "Configuration loading module",
    .dependencies = &.{},
};

var global_config: model.Config = undefined;
var config_loaded: bool = false;
var g_config_mutex: std.atomic.Mutex = .unlocked;

fn lockConfig() void {
    while (!g_config_mutex.tryLock()) std.atomic.spinLoopHint();
}

pub fn setEnviron(map: *const std.process.Environ.Map) void {
    service.setEnviron(map);
}

pub fn init() !void {
    service.initConfigAllocations(core.getGlobalAllocator());
    // Fail fast on an existing-but-invalid config (bad env var, malformed
    // file). Defaults are only for a genuinely absent file — silently running
    // production on defaults is how a wrong database password ships.
    global_config = service.ConfigService.loadConfig(core.getGlobalAllocator()) catch |err| switch (err) {
        error.ConfigFileNotFound => service.ConfigService.defaultConfig(),
        else => {
            core.logJson(.{ .event = "config_load_failed", .module = "config", .level = "error", .err = @errorName(err) });
            return err;
        },
    };
    config_loaded = true;
    std.log.info("ConfigModule initialized (config.yaml via zmodu YamlParser)", .{});
}

pub fn deinit() void {
    service.deinitConfigAllocations(core.getGlobalAllocator());
    config_loaded = false;
    std.log.info("ConfigModule deinitialized", .{});
}

pub fn getConfig() model.Config {
    lockConfig();
    defer g_config_mutex.unlock();
    if (!config_loaded) {
        global_config = service.ConfigService.defaultConfig();
        config_loaded = true;
    }
    return global_config;
}

/// The credential accepted in `X-Admin-Secret` (and by `/auth/get_admin_token`,
/// and as the seeded admin account password).
///
/// `[admin] secret` when configured; otherwise the legacy `[jwt] secret`
/// fallback (startup warns). Keeping this in one place means the admin gate,
/// token issuance and account seeding always agree.
pub fn effectiveAdminSecret(cfg: model.Config) []const u8 {
    if (cfg.admin.secret.len > 0) return cfg.admin.secret;
    return cfg.jwt.secret;
}

/// True when the admin credential is still the JWT signing secret.
pub fn adminSecretIsFallback(cfg: model.Config) bool {
    return cfg.admin.secret.len == 0;
}

/// Shared production-secret guard. Keep this predicate in one place so startup
/// checks, admin seeding and admin-token issuance cannot drift apart.
///
/// Rejected: anything shorter than 16 chars, every value this repository has
/// ever shipped as a default (`zim-local-admin-*` is the historic local dev
/// value), the generic placeholders, and the whole `zim-*` default namespace —
/// an operator-generated production secret is never named after the product.
pub fn isWeakJwtSecret(secret: []const u8) bool {
    if (secret.len < 16) return true;
    const shipped = [_][]const u8{
        "zim-local-admin-2026-7f3c9a2e4b1d",
        "zim-secret",
        "zim-secret-change-in-production",
        "change-me-in-production",
        "changeme-in-production",
        "changeme",
    };
    for (shipped) |bad| {
        if (std.ascii.eqlIgnoreCase(secret, bad)) return true;
    }
    if (std.ascii.startsWithIgnoreCase(secret, "zim-")) return true;
    return false;
}

/// Object-storage credentials have the same "shipped default" problem as the
/// JWT secret: RustFS/S3 defaults (`zim` / `zim-secret`) are in every template.
/// An empty pair means the storage feature is unconfigured; anything else must
/// not be a repository default or a trivially short secret.
pub fn isWeakObjectStorageSecret(access_key: []const u8, secret_key: []const u8) bool {
    if (access_key.len == 0 and secret_key.len == 0) return false;
    if (secret_key.len < 8) return true;
    const weak_keys = [_][]const u8{ "zim", "access_key", "access-key", "admin", "minio", "rustfs" };
    for (weak_keys) |bad| {
        if (std.ascii.eqlIgnoreCase(access_key, bad)) return true;
    }
    const weak_secrets = [_][]const u8{
        "zim-secret",
        "secret",
        "secret_key",
        "secret-key",
        "changeme",
        "change-me",
        "minioadmin",
    };
    for (weak_secrets) |bad| {
        if (std.ascii.eqlIgnoreCase(secret_key, bad)) return true;
    }
    if (std.ascii.startsWithIgnoreCase(secret_key, "zim-")) return true;
    return false;
}

/// Hot-reload config.yaml. Values read dynamically at call time (webhook
/// filters, log path, etc.) take effect immediately; connection pools and
/// ports still require a restart. Parse failure falls back to defaults.
pub fn reload() void {
    lockConfig();
    defer g_config_mutex.unlock();
    const next = service.ConfigService.loadConfig(core.getGlobalAllocator()) catch |err| {
        // Keep the current generation: a half-written file must not swap the
        // process onto defaults.
        core.logJson(.{ .event = "config_reload_failed", .module = "config", .level = "warn", .err = @errorName(err) });
        return;
    };
    service.retireConfigAllocations(core.getGlobalAllocator());
    service.initConfigAllocations(core.getGlobalAllocator());
    global_config = next;
    config_loaded = true;
    core.logInfo("ConfigModule reloaded", .{});
}

const config_paths = [_][]const u8{ "config/config.yaml", "../config/config.yaml" };

/// mtime of the config file (null if unreadable) — for change detection.
pub fn configFileMtime(io: std.Io) ?i128 {
    const dir = std.Io.Dir.cwd();
    if (service.configPathOverridePublic()) |path| {
        const st = dir.statFile(io, path, .{}) catch return null;
        return st.mtime.nanoseconds;
    }
    for (config_paths) |path| {
        const st = dir.statFile(io, path, .{}) catch continue;
        return st.mtime.nanoseconds;
    }
    return null;
}
