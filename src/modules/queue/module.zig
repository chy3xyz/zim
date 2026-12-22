const zmodu = @import("zmodu");

pub const info = zmodu.api.Module{
    .name = "queue",
    .description = "PGMQ message queue wrapper",
    .dependencies = &.{"db_postgres"},
    .runtime = .{ .max_concurrent = 50 },
};
pub const init = @import("api.zig").init;
pub const deinit = @import("api.zig").deinit;
