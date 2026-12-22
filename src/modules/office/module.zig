const zmodu = @import("zmodu");

pub const info = zmodu.api.Module{
    .name = "office",
    .description = "Work moments and social features",
    .dependencies = &.{ "user", "db_postgres" },
    .runtime = .{ .max_concurrent = 50 },
    .public = &.{ "api.zig", "service.zig", "contracts/model.zig", "moments/store.zig", "tags/store.zig", "collects/store.zig" },
    .domains = &.{
        .{ .name = "contracts", .path = "contracts", .public = &.{"model.zig"} },
        .{ .name = "moments", .path = "moments", .public = &.{"store.zig"}, .allowed = &.{"contracts"} },
        .{ .name = "tags", .path = "tags", .public = &.{"store.zig"}, .allowed = &.{"contracts"} },
        .{ .name = "collects", .path = "collects", .public = &.{"store.zig"}, .allowed = &.{"contracts"} },
    },
};
pub const init = @import("api.zig").init;
pub const deinit = @import("api.zig").deinit;
