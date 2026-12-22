const zmodu = @import("zmodu");

pub const info = zmodu.api.Module{
    .name = "ws_fanout",
    .description = "Cross-replica WebSocket push (PostgreSQL LISTEN/NOTIFY or zmodu bus)",
    .dependencies = &.{ "db_postgres", "websocket", "config" },
};
pub const init = @import("api.zig").init;
pub const deinit = @import("api.zig").deinit;
