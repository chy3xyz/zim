const std = @import("std");
const core = @import("core");
const config_mod = @import("../config/api.zig");
const third_mod = @import("../third/api.zig");
const persistence = @import("persistence.zig");

pub const CrontaskService = struct {
    pers: persistence.CrontaskPersistence,
    owner: [16]u8 = undefined,
    owner_set: bool = false,

    pub fn init(db: *@import("../db_postgres/service.zig").PostgresClient) CrontaskService {
        return .{ .pers = persistence.CrontaskPersistence.init(db) };
    }

    /// One instance runs each scheduled job per cycle; the lease is re-taken
    /// every hour and expires so a crash cannot wedge the job.
    pub fn acquireLease(self: *CrontaskService, name: []const u8) bool {
        if (!self.owner_set) {
            core.secureRandomBytes(&self.owner);
            self.owner_set = true;
        }
        const hex = std.fmt.bytesToHex(self.owner, .lower);
        const acquired = self.pers.acquireLease(name, &hex);
        // The lease row only stores the random owner token; log the attempt so
        // operators can tell which replica actually ran a scheduled job (and
        // that exactly one replica acquired it).
        core.logJson(.{
            .event = "crontask_lease",
            .task = name,
            .owner = hex[0..],
            .acquired = acquired,
            .instance = config_mod.getConfig().gateway.instance_id,
        });
        return acquired;
    }

    pub fn ensureTables(self: *CrontaskService) !void {
        return self.pers.ensureTables();
    }

    pub fn cleanupOldMessages(self: *CrontaskService, retention_days: i32) !usize {
        return self.pers.cleanupOldMessages(retention_days);
    }

    pub fn cleanupRevokedMessages(self: *CrontaskService) !usize {
        return self.pers.cleanupRevokedMessages();
    }

    pub fn queueDepth(self: *CrontaskService) usize {
        return self.pers.queueDepth();
    }
    pub fn cleanupOldAuthTokens(self: *CrontaskService) !usize {
        return self.pers.cleanupOldAuthTokens();
    }

    pub fn cleanupSyncChanges(self: *CrontaskService, retention_days: i32) !usize {
        return self.pers.cleanupSyncChanges(retention_days);
    }
};

/// Deliver pending webhook events via HTTP POST using curl
pub fn deliverWebhookEvents(io: std.Io) !void {
    const cfg = config_mod.getConfig().webhook;
    if (!cfg.enabled or cfg.url.len == 0) return;

    const allocator = core.getAllocator();
    const result = third_mod.getPendingWebhookEvents(allocator, 100) catch |err| {
        std.log.err("[Crontask] Failed to get pending webhook events: {}", .{err});
        return;
    };
    defer {
        for (result.events) |ev| {
            allocator.free(ev.event_type);
            allocator.free(ev.payload);
        }
        allocator.free(result.events);
    }

    if (result.events.len == 0) return;

    std.log.info("[Crontask] Delivering {d} webhook events to {s}", .{ result.events.len, cfg.url });

    for (result.events) |ev| {
        const success = sendWebhookViaCurl(io, cfg.url, cfg.secret, ev.event_type, ev.payload) catch |err| {
            std.log.err("[Crontask] Webhook delivery failed for event {d}: {}", .{ ev.id, err });
            continue;
        };

        if (success) {
            third_mod.markWebhookEventDelivered(ev.id) catch |err| {
                std.log.err("[Crontask] Failed to mark webhook event {d} delivered: {}", .{ ev.id, err });
            };
        } else {
            std.log.warn("[Crontask] Webhook delivery returned non-success for event {d}", .{ev.id});
        }
    }
}

fn sendWebhookViaCurl(io: std.Io, url: []const u8, secret: []const u8, event_type: []const u8, payload: []const u8) !bool {
    const allocator = core.getAllocator();

    // `payload` is stored as validated JSON, so embed it as a JSON value.
    // Build without a fixed-size buffer: message payloads can exceed 4 KiB.
    const body = try std.fmt.allocPrint(allocator, "{{\"eventType\":\"{s}\",\"payload\":{s},\"timestamp\":{d}}}", .{ event_type, payload, currentMillis() });
    defer allocator.free(body);

    var argv = std.ArrayList([]const u8).empty;
    defer argv.deinit(allocator);
    try argv.appendSlice(allocator, &.{
        "curl",       "-s",                             "-o",      "/dev/null", "-w", "%{http_code}",
        "--max-time", "5",                              "--retry", "2",         "-X", "POST",
        "-H",         "Content-Type: application/json",
    });

    // The webhook secret is long-lived: pass it through a 0600 curl `--config`
    // file instead of argv, where `ps` / `/proc/<pid>/cmdline` expose it.
    var secret_cfg_path: ?[]u8 = null;
    defer if (secret_cfg_path) |path| {
        core.deletePrivateTempFile(io, path);
        allocator.free(path);
    };
    if (secret.len > 0) {
        const secret_header = try std.fmt.allocPrint(allocator, "X-Webhook-Secret: {s}", .{secret});
        defer allocator.free(secret_header);
        const headers = [_][]const u8{secret_header};
        secret_cfg_path = try core.writeCurlHeaderConfig(io, allocator, &headers);
        try argv.appendSlice(allocator, &.{ "--config", secret_cfg_path.? });
    }
    try argv.appendSlice(allocator, &.{ "-d", body, url });

    const result = std.process.run(allocator, io, .{ .argv = argv.items }) catch |err| {
        std.log.err("[Crontask] Failed to run curl: {}", .{err});
        return false;
    };
    defer {
        allocator.free(result.stdout);
        allocator.free(result.stderr);
    }

    if (result.stdout.len >= 1 and result.stdout[0] == '2') {
        return true;
    }
    return false;
}

fn currentMillis() i64 {
    return core.unixNowMillis();
}
