const zmodu = @import("zmodu");

pub const info = zmodu.api.Module{
    .name = "push",
    .description = "Push notification worker - online filter, DND filter, offline push queue delivery (gateway or FCM/APNs)",
    .dependencies = &.{ "config", "queue", "user", "conversation", "third", "event_bus", "group", "websocket" },
    .domains = &.{
        .{ .name = "vendor", .path = "vendor", .public = &.{"vendor.zig"} },
    },
    .runtime = .{
        .worker_count = 2,
        .max_concurrent = 100,
    },
};
pub const init = @import("api.zig").init;
pub const deinit = @import("api.zig").deinit;
