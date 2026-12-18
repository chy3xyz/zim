const std = @import("std");
const model = @import("config/model.zig");
const service = @import("config/service.zig");
const root = @import("config/root.zig");

pub const info = root.info;
pub const init = root.init;
pub const deinit = root.deinit;

/// Pass the process environment (Zig 0.17 `Init.environ_map`) before startup so
/// `ZIM_CONFIG` and `${ENV}` expansion work.
pub fn setEnviron(map: *const std.process.Environ.Map) void {
    root.setEnviron(map);
}

// Re-export models
pub const DatabaseConfig = model.DatabaseConfig;
pub const GatewayConfig = model.GatewayConfig;
pub const JwtConfig = model.JwtConfig;
pub const AuthConfig = model.AuthConfig;
pub const RedisConfig = model.RedisConfig;
pub const QueueConfig = model.QueueConfig;
pub const ObjectStorageConfig = model.ObjectStorageConfig;
pub const AdminConfig = model.AdminConfig;
pub const PushConfig = model.PushConfig;
pub const RtcConfig = model.RtcConfig;
pub const BotConfig = model.BotConfig;
pub const WebhookConfig = model.WebhookConfig;
pub const ClusterConfig = model.ClusterConfig;
pub const Config = model.Config;

// Re-export service API
pub const defaultConfig = service.ConfigService.defaultConfig;
pub const loadConfig = service.ConfigService.loadConfig;
pub const getConfig = root.getConfig;
pub const isWeakJwtSecret = root.isWeakJwtSecret;
pub const isWeakObjectStorageSecret = root.isWeakObjectStorageSecret;
pub const effectiveAdminSecret = root.effectiveAdminSecret;
pub const adminSecretIsFallback = root.adminSecretIsFallback;
pub const reload = root.reload;
pub const configFileMtime = root.configFileMtime;
