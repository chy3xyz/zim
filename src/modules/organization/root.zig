const std = @import("std");
const core = @import("core");
const db_mod = @import("../db_postgres/service.zig");
const service = @import("service.zig");

var g_service: ?service.OrganizationService = null;

pub fn init() !void {
    const db = db_mod.getClient();
    g_service = service.OrganizationService.init(core.serviceAllocator(), db);
    std.log.info("OrganizationModule initialized with PostgreSQL", .{});
}

pub fn deinit() void {
    if (g_service) |*s| s.pers.deinit();
    g_service = null;
    std.log.info("OrganizationModule deinitialized", .{});
}

pub fn getService() *service.OrganizationService {
    return &g_service.?;
}
