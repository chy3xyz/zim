const zmodu = @import("zmodu");

pub const info = zmodu.api.Module{
    .name = "admin",
    .description = "Admin surface: registration toggle, user blocks, app versions, onboarding defaults, notification accounts (Go open-im-chat aligned)",
    .dependencies = &.{ "config", "db_postgres" },
};
pub const init = @import("service.zig").init;
pub const deinit = @import("service.zig").deinit;
