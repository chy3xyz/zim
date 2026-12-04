const std = @import("std");
const core = @import("core");
const model = @import("model.zig");
const persistence = @import("persistence.zig");
const presign = @import("presign.zig");

pub const ThirdService = struct {
    allocator: std.mem.Allocator,
    pers: persistence.ThirdPersistence,
    storage_config: model.ObjectStorageConfig,
    storage_owned: bool = false,
    inited: bool,

    pub fn init(allocator: std.mem.Allocator) ThirdService {
        return .{
            .allocator = allocator,
            .pers = persistence.ThirdPersistence.init(allocator, null),
            .storage_config = undefined,
            .inited = false,
        };
    }

    pub fn deinit(self: *ThirdService) void {
        self.releaseStorageConfig();
    }

    fn releaseStorageConfig(self: *ThirdService) void {
        if (!self.storage_owned) return;
        const allocator = core.getGlobalAllocator();
        allocator.free(self.storage_config.endpoint);
        allocator.free(self.storage_config.access_key);
        allocator.free(self.storage_config.secret_key);
        allocator.free(self.storage_config.bucket);
        allocator.free(self.storage_config.region);
        allocator.free(self.storage_config.public_endpoint);
        self.storage_owned = false;
        self.inited = false;
    }

    pub fn initStorage(self: *ThirdService, cfg: model.ObjectStorageConfig, db: *@import("../../modules/db_postgres.zig").PostgresClient) !void {
        self.releaseStorageConfig();
        const allocator = core.getGlobalAllocator();
        const endpoint = try allocator.dupe(u8, cfg.endpoint);
        errdefer allocator.free(endpoint);
        const access_key = try allocator.dupe(u8, cfg.access_key);
        errdefer allocator.free(access_key);
        const secret_key = try allocator.dupe(u8, cfg.secret_key);
        errdefer allocator.free(secret_key);
        const bucket = try allocator.dupe(u8, cfg.bucket);
        errdefer allocator.free(bucket);
        const region = try allocator.dupe(u8, cfg.region);
        errdefer allocator.free(region);
        const public_endpoint = try allocator.dupe(u8, cfg.public_endpoint);
        errdefer allocator.free(public_endpoint);

        self.storage_config = .{
            .endpoint = endpoint,
            .access_key = access_key,
            .secret_key = secret_key,
            .bucket = bucket,
            .region = region,
            .use_ssl = cfg.use_ssl,
            .force_path_style = cfg.force_path_style,
            .public_endpoint = public_endpoint,
        };
        self.storage_owned = true;
        self.pers = persistence.ThirdPersistence.init(self.allocator, db);
        self.inited = true;
        std.log.info("Third module initialized with S3 object storage endpoint: {s} (path_style={}, public_endpoint={s})", .{ endpoint, cfg.force_path_style, public_endpoint });
    }

    pub fn isInited(self: *ThirdService) bool {
        return self.inited;
    }

    pub fn getConfig(self: *ThirdService) model.ObjectStorageConfig {
        return self.storage_config;
    }

    // ── FCM Token Management ─────────────────────────────────────

    pub fn saveFCMToken(self: *ThirdService, user_id: []const u8, platform_id: i32, fcm_token: []const u8) !void {
        return self.pers.saveFCMToken(user_id, platform_id, fcm_token);
    }

    pub fn getFCMToken(self: *ThirdService, user_id: []const u8, platform_id: i32) !?[]const u8 {
        return self.pers.getFCMToken(user_id, platform_id);
    }

    /// All device push tokens for a user (APNs/FCM selected by platform_id).
    /// Caller owns each token string and the slice.
    pub fn getDeviceTokens(self: *ThirdService, allocator: std.mem.Allocator, user_id: []const u8) ![]model.DeviceToken {
        return self.pers.getDeviceTokens(allocator, user_id);
    }

    pub fn deleteDeviceToken(self: *ThirdService, user_id: []const u8, token: []const u8) !void {
        return self.pers.deleteDeviceToken(user_id, token);
    }

    // ── Log Management ───────────────────────────────────────────

    pub fn saveLog(self: *ThirdService, user_id: []const u8, platform: i32, file_url: []const u8) !void {
        return self.pers.saveLog(user_id, platform, file_url);
    }

    pub fn searchLogs(self: *ThirdService, allocator: std.mem.Allocator, user_id: ?[]const u8, platform: ?i32, start_time: ?i64, end_time: ?i64, page_number: i32, show_number: i32) !model.SearchLogsResult {
        return self.pers.searchLogs(allocator, user_id, platform, start_time, end_time, page_number, show_number);
    }

    // ── Webhook Event Queue ──────────────────────────────────────

    pub fn queueWebhookEvent(self: *ThirdService, event_type: []const u8, payload: []const u8) !void {
        return self.pers.queueWebhookEvent(event_type, payload);
    }

    pub fn getPendingWebhookEvents(self: *ThirdService, allocator: std.mem.Allocator, limit: i32) !model.WebhookEventsResult {
        return self.pers.getPendingWebhookEvents(allocator, limit);
    }

    pub fn markWebhookEventDelivered(self: *ThirdService, event_id: i32) !void {
        return self.pers.markWebhookEventDelivered(event_id);
    }

    // ── S3-compatible presigned URL (AWS SigV4) ─────────────────
    //
    // Addressing is chosen by `force_path_style`:
    //   path-style:    scheme://host/bucket/key  (Host: host)
    //   virtual-host:  scheme://bucket.host/key  (Host: bucket.host)
    // `public_endpoint` overrides the host in both the URL and the signed
    // `Host` header so clients can reach storage through a NAT/proxy while the
    // server keeps using the internal endpoint.

    pub fn presignedUrl(self: *ThirdService, allocator: std.mem.Allocator, method: []const u8, object_key: []const u8, expiry_seconds: u32) ![]const u8 {
        const signed = try presign.presignAt(allocator, self.storage_config, method, object_key, expiry_seconds, core.unixNowSeconds());
        return signed.takeUrl(allocator);
    }

    pub fn accessUrl(self: *ThirdService, allocator: std.mem.Allocator, object_key: []const u8, expiry_seconds: u32) ![]const u8 {
        return self.presignedUrl(allocator, "GET", object_key, expiry_seconds);
    }
};
