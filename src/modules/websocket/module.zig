const zmodu = @import("zmodu");

pub const info: zmodu.api.Module = .{
    .name = "websocket",
    .description = "WebSocket server for real-time IM communication",
    .dependencies = &.{ "config", "auth", "event_bus", "conversation", "message", "user" },
    .public = &.{ "api.zig", "protocol/model.zig", "protocol/service.zig", "protocol/gzip.zig", "transport/ws_conn.zig", "transport/ws_bus.zig" },
    .domains = &.{
        .{ .name = "protocol", .path = "protocol", .public = &.{ "model.zig", "service.zig", "gzip.zig" } },
        .{ .name = "transport", .path = "transport", .public = &.{ "ws_conn.zig", "ws_bus.zig" }, .allowed = &.{"protocol"} },
    },
    .runtime = .{
        .worker_count = 4,
        .max_concurrent = 1000,
    },
};
pub const init = @import("api.zig").init;
pub const deinit = @import("api.zig").deinit;
