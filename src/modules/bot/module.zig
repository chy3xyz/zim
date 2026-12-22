const zmodu = @import("zmodu");

pub const info = zmodu.api.Module{
    .name = "bot",
    .description = "Self-hosted bot agents: robot IM accounts + in-process OpenAI-compatible replies",
    .dependencies = &.{ "config", "db_postgres", "group", "message" },
};
pub const init = @import("service.zig").init;
pub const deinit = @import("service.zig").deinit;
