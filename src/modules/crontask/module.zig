const zmodu = @import("zmodu");

pub const info = zmodu.api.Module{
    .name = "crontask",
    .description = "Background cron tasks: message cleanup, webhook delivery, stats refresh",
    .dependencies = &.{ "db_postgres", "config", "third" },
    .runtime = .{ .max_concurrent = 10 },
    .domains = &.{
        .{ .name = "webhooks", .path = "webhooks", .public = &.{"deliver.zig"} },
    },
};
pub const init = @import("api.zig").init;
pub const deinit = @import("api.zig").deinit;
