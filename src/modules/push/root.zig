const std = @import("std");
const core = @import("core");
const zmodu = @import("zmodu");
const config_mod = @import("../config.zig");
const service = @import("service.zig");
const vendor = @import("vendor.zig");

pub const info = zmodu.api.Module{
    .name = "push",
    .description = "Push notification worker - online filter, DND filter, offline push queue delivery (gateway or FCM/APNs)",
    .dependencies = &.{
        "config",
        "queue",
        "user",
        "conversation",
        "third",
    },
    .runtime = .{
        .worker_count = 2,
        .max_concurrent = 100,
    },
};

var g_service: ?service.PushService = null;
var g_running = std.atomic.Value(bool).init(false);
var g_thread: ?std.Thread = null;

pub fn init() !void {
    g_service = service.PushService.init(core.serviceAllocator());
    const cfg = config_mod.getConfig().push;
    vendor.validateConfig(core.getAllocator(), cfg) catch |err| {
        // Keep the queue intact rather than spamming vendors with a broken
        // credential set; the operator fixes config and restarts.
        service.setVendorConfigValid(false);
        core.logJson(.{
            .event = "push_vendor_config_invalid",
            .err = @errorName(err),
            .level = "warn",
        });
    };
    if (service.vendorReady() and cfg.offline_url.len > 0) {
        core.logJson(.{
            .event = "push_delivery_mode",
            .mode = "external_gateway",
            .note = "offline_url set; vendor credentials are accepted but not used",
        });
    } else if (service.vendorReady()) {
        core.logJson(.{
            .event = "push_delivery_mode",
            .mode = "vendor",
            .fcm = vendor.fcmConfigured(cfg),
            .apns = vendor.apnsConfigured(cfg),
        });
    }
    g_running.store(true, .release);
    g_thread = try std.Thread.spawn(.{}, pushLoop, .{});
    std.log.info("PushModule initialized", .{});
}

pub fn deinit() void {
    g_running.store(false, .release);
    if (g_thread) |t| {
        t.join();
        g_thread = null;
    }
    if (g_service) |*p| p.deinit();
    g_service = null;
    std.log.info("PushModule deinitialized", .{});
}

fn pushLoop() void {
    var failing = false;
    while (g_running.load(.acquire)) {
        const cfg = config_mod.getConfig().push;
        if (cfg.offline_url.len > 0 or service.vendorReady()) {
            processQueueOnce() catch |err| {
                if (!failing) {
                    core.logJson(.{ .event = "push_worker_error", .err = @errorName(err) });
                    failing = true;
                }
                std.Io.sleep(core.getIo(), .{ .nanoseconds = 500_000_000 }, .real) catch {}; // audit: ignore b10 — cancellation during shutdown
                continue;
            };
            failing = false;
        }
        std.Io.sleep(core.getIo(), .{ .nanoseconds = 500_000_000 }, .real) catch {}; // audit: ignore b10 — cancellation during shutdown
    }
}

fn processQueueOnce() !void {
    if (g_service) |*p| try p.processQueue();
}

pub fn getService() *service.PushService {
    return &g_service.?;
}
