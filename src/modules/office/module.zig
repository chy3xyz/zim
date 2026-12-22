const zmodu = @import("zmodu");

pub const info = zmodu.api.Module{
    .name = "office",
    .description = "Work moments and social features",
    .dependencies = &.{ "user", "db_postgres" },
    .runtime = .{ .max_concurrent = 50 },
};
pub const init = @import("api.zig").init;
pub const deinit = @import("api.zig").deinit;
