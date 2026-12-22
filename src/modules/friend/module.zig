const zmodu = @import("zmodu");

pub const info = zmodu.api.Module{
    .name = "friend",
    .description = "Friend relationships - requests, accept/decline, blacklist",
    .dependencies = &.{ "user", "db_postgres", "event_bus", "third" },
    .runtime = .{ .max_concurrent = 100 },
};
pub const init = @import("api.zig").init;
pub const deinit = @import("api.zig").deinit;
