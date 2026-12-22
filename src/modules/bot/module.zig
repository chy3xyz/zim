const zmodu = @import("zmodu");

pub const info = zmodu.api.Module{
    .name = "bot",
    .description = "Self-hosted bot agents: robot IM accounts + in-process OpenAI-compatible replies",
    .dependencies = &.{ "config", "db_postgres", "group", "message" },
    .domains = &.{
        .{ .name = "agents", .path = "agents", .public = &.{ "model.zig", "store.zig" } },
        .{ .name = "runtime", .path = "runtime", .public = &.{"worker.zig"}, .allowed = &.{"agents"} },
    },
};
pub const init = @import("service.zig").init;
pub const deinit = @import("service.zig").deinit;
