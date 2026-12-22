const zmodu = @import("zmodu");

pub const info = zmodu.api.Module{
    .name = "third",
    .description = "Third-party services: RustFS object storage, FCM tokens, logs",
    .dependencies = &.{ "config", "db_postgres" },
    .public = &.{ "api.zig", "service.zig", "model.zig", "webhook/webhook.zig", "storage/model.zig" },
    .domains = &.{
        .{ .name = "webhook", .path = "webhook", .public = &.{"webhook.zig"} },
        .{ .name = "object_storage", .path = "storage", .public = &.{ "model.zig", "presign.zig" } },
    },
    .runtime = .{
        .cb_failure_threshold = 5,
        .cb_timeout_seconds = 30,
        .cb_half_open_max_calls = 2,
    },
};
pub const init = @import("api.zig").init;
pub const deinit = @import("api.zig").deinit;
