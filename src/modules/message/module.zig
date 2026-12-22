const zmodu = @import("zmodu");

pub const info = zmodu.api.Module{
    .name = "message",
    .description = "Message storage - send, recall, delete, pagination, conversation auto-management",
    .dependencies = &.{ "conversation", "group", "db_postgres", "config", "event_bus", "friend", "third" },
    .runtime = .{
        .max_concurrent = 200,
        .cb_failure_threshold = 10,
        .cb_timeout_seconds = 10,
    },
};
pub const init = @import("api.zig").init;
pub const deinit = @import("api.zig").deinit;
