pub const ObjectStorageConfig = struct {
    endpoint: []const u8,
    access_key: []const u8,
    secret_key: []const u8,
    bucket: []const u8,
    region: []const u8,
    use_ssl: bool,
    /// true: `scheme://host/bucket/key` (RustFS/custom endpoints, default).
    /// false: `scheme://bucket.host/key` (AWS S3 virtual-host style).
    force_path_style: bool = true,
    /// Optional client-reachable `host[:port]`. When set, presigned URLs are
    /// signed for and point at this host instead of `endpoint`.
    public_endpoint: []const u8 = "",
};

pub const LogEntry = struct {
    id: i64,
    user_id: []const u8,
    platform: i32,
    file_url: []const u8,
    created_at: i64,
};

pub const WebhookEvent = struct {
    id: i32,
    event_type: []const u8,
    payload: []const u8,
};

pub const SearchLogsResult = struct {
    logs: []LogEntry,
    total: i32,
};

pub const WebhookEventsResult = struct {
    events: []WebhookEvent,
    total: i32,
};

/// One registered push device token. `platform_id` follows OpenIM platform
/// constants and selects the delivery vendor (APNs vs FCM) at push time.
pub const DeviceToken = struct {
    token: []const u8,
    platform_id: i32,
};
