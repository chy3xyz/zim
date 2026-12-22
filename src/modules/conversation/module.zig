const zmodu = @import("zmodu");

pub const info = zmodu.api.Module{
    .name = "conversation",
    .description = "Conversation management - CRUD, participants, seq tracking",
    .dependencies = &.{ "user", "db_postgres", "event_bus" },
    .runtime = .{ .max_concurrent = 100 },
};
pub const init = @import("api.zig").init;
pub const deinit = @import("api.zig").deinit;
