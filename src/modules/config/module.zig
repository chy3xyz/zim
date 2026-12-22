const zmodu = @import("zmodu");

pub const info = zmodu.api.Module{
    .name = "config",
    .description = "Configuration loading module",
    .dependencies = &.{},
};
pub const init = @import("api.zig").init;
pub const deinit = @import("api.zig").deinit;
