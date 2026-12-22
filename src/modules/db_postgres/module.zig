const zmodu = @import("zmodu");

pub const info = zmodu.api.Module{
    .name = "db_postgres",
    .description = "PostgreSQL database module using libpq",
    .dependencies = &.{"config"},
    .runtime = .{
        .max_concurrent = 100,
        .cb_failure_threshold = 10,
        .cb_success_threshold = 2,
        .cb_timeout_seconds = 10,
        .cb_half_open_max_calls = 2,
    },
};
pub const init = @import("service.zig").init;
pub const deinit = @import("service.zig").deinit;
