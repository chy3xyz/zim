const zmodu = @import("zmodu");

pub const info = zmodu.api.Module{
    .name = "gateway",
    .description = "HTTP + WebSocket gateway for client communication",
    .dependencies = &.{ "config", "auth", "user", "admin", "bot", "conversation", "db_postgres", "friend", "group", "message", "office", "organization", "third", "websocket", "ws_fanout" },
    .runtime = .{
        .max_concurrent = 500,
        .max_qps = 5000,
    },
    .aggregate = &.{"handlers"},
    .domains = &.{
        .{ .name = "rtc", .path = "rtc", .public = &.{ "model.zig", "sfu.zig", "store.zig" } },
    },
};
pub const deinit = @import("api.zig").deinit;
