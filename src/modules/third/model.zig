const storage_model = @import("storage/model.zig");
pub const ObjectStorageConfig = storage_model.ObjectStorageConfig;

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
