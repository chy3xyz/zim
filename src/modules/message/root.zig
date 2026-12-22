const std = @import("std");
const core = @import("core");
const db_mod = @import("../db_postgres/service.zig");
const service = @import("service.zig");

var g_service: ?service.MessageService = null;

pub fn init() !void {
    const db = db_mod.getClient();
    g_service = service.MessageService.init(core.serviceAllocator(), db);
    std.log.info("MessageModule initialized with PostgreSQL", .{});
}

pub fn deinit() void {
    g_service = null;
    std.log.info("MessageModule deinitialized", .{});
}

pub fn getService() *service.MessageService {
    return &g_service.?;
}
