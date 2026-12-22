const zmodu = @import("zmodu");

pub const info = zmodu.api.Module{
    .name = "group",
    .description = "Group chat - CRUD, member management, roles, applications",
    .dependencies = &.{ "user", "db_postgres", "event_bus", "third" },
    .runtime = .{ .max_concurrent = 100 },
    .domains = &.{
        .{ .name = "notification", .path = "notification", .public = &.{"notify.zig"} },
    },
};
pub const init = @import("api.zig").init;
pub const deinit = @import("api.zig").deinit;
