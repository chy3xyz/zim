const zmodu = @import("zmodu");

pub const info = zmodu.api.Module{
    .name = "auth",
    .description = "JWT authentication - login, register, token management",
    .dependencies = &.{ "user", "config", "db_postgres", "admin" },
    .runtime = .{
        .max_qps = 300,
        .cb_failure_threshold = 5,
        .cb_timeout_seconds = 15,
    },
};
pub const init = @import("api.zig").init;
pub const deinit = @import("api.zig").deinit;
