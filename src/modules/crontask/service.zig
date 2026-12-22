const std = @import("std");
const core = @import("core");
const config_mod = @import("../config/api.zig");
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
