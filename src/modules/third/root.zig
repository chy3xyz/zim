const std = @import("std");
const core = @import("core");
const service = @import("service.zig");

var g_service: ?service.ThirdService = null;

pub fn init() !void {
    g_service = service.ThirdService.init(core.serviceAllocator());
    std.log.info("Third module init (deferred to main.zig)", .{});
}

pub fn deinit() void {
    if (g_service) |*s| s.deinit();
    g_service = null;
    std.log.info("Third module deinitialized", .{});
}

pub fn getService() *service.ThirdService {
    return &g_service.?;
}
