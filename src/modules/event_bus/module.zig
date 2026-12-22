const zmodu = @import("zmodu");

pub const info = zmodu.api.Module{
    .name = "event_bus",
    .description = "Event-driven communication module (backed by core infrastructure)",
    .dependencies = &.{},
};
pub const init = @import("api.zig").init;
pub const deinit = @import("api.zig").deinit;
