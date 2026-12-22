const std = @import("std");
const core = @import("core");
const db_mod = @import("../db_postgres/service.zig");

pub const CrontaskPersistence = struct {
    db: *db_mod.PostgresClient,

    pub fn init(db: *db_mod.PostgresClient) CrontaskPersistence {
        return CrontaskPersistence{ .db = db };
    }

    pub fn ensureTables(self: *CrontaskPersistence) !void {
        const sql =
            "CREATE TABLE IF NOT EXISTS webhook_events (" ++
            "  id SERIAL PRIMARY KEY," ++
            "  event_type VARCHAR(64) NOT NULL," ++
            "  payload TEXT NOT NULL," ++
            "  created_at TIMESTAMP NOT NULL DEFAULT NOW()," ++
            "  delivered BOOLEAN NOT NULL DEFAULT FALSE," ++
            "  delivered_at TIMESTAMP" ++
            ")";

        _ = self.db.exec(sql) catch |err| {
            core.logJson(.{ .event = "crontask_init_failed", .module = "crontask", .level = "error", .err = @errorName(err) });
            return err;
        };
    }

    pub fn cleanupOldMessages(self: *CrontaskPersistence, retention_days: i32) !usize {
        const sql = try std.fmt.allocPrint(core.getAllocator(), "DELETE FROM messages WHERE create_time < NOW() - INTERVAL '{d} days' AND is_revoke = TRUE", .{retention_days});
        defer core.getAllocator().free(sql);

        const affected = self.db.exec(sql) catch |err| {
            std.log.err("[Crontask] Failed to cleanup old messages: {}", .{err});
            return err;
        };
        return affected;
    }

    pub fn cleanupRevokedMessages(self: *CrontaskPersistence) !usize {
        const sql = "DELETE FROM messages WHERE is_revoke = TRUE AND create_time < NOW() - INTERVAL '7 days'";
        const affected = self.db.exec(sql) catch |err| {
            std.log.err("[Crontask] Failed to cleanup revoked messages: {}", .{err});
            return err;
        };
        return affected;
    }

    /// Try to become the single runner of `name` for the next 10 minutes.
    /// Returns false when another live instance owns the lease.
    pub fn acquireLease(self: *CrontaskPersistence, name: []const u8, owner: []const u8) bool {
        const result = self.db.queryParams(
            "INSERT INTO zim_leases (name, owner, expires_at) VALUES ($1, $2, NOW() + INTERVAL '10 minutes') " ++
                "ON CONFLICT (name) DO UPDATE SET owner = EXCLUDED.owner, expires_at = EXCLUDED.expires_at " ++
                "WHERE zim_leases.expires_at < NOW() OR zim_leases.owner = EXCLUDED.owner " ++
                "RETURNING owner",
            &.{ .{ .string = name }, .{ .string = owner } },
        ) catch return false;
        defer {
            for (result.rows) |row| {
                for (row) |cell| core.getAllocator().free(cell);
                core.getAllocator().free(row);
            }
            core.getAllocator().free(result.rows);
        }
        if (result.rows.len == 0) return false;
        return std.mem.eql(u8, result.rows[0][0], owner);
    }

    pub fn cleanupSyncChanges(self: *CrontaskPersistence, retention_days: i32) !usize {
        const delete_sql = try std.fmt.allocPrint(core.getAllocator(), "DELETE FROM sync_changes WHERE changed_at < NOW() - INTERVAL '{d} days'", .{retention_days});
        defer core.getAllocator().free(delete_sql);
        const affected = self.db.exec(delete_sql) catch |err| {
            core.logJson(.{ .event = "crontask_sync_cleanup_failed", .module = "crontask", .level = "error", .err = @errorName(err) });
            return err;
        };
        // Any client below the oldest retained change must full-refresh.
        _ = self.db.exec(
            "UPDATE sync_heads h SET min_version = COALESCE((SELECT MIN(c.version) FROM sync_changes c WHERE c.scope = h.scope AND c.owner_key = h.owner_key), h.version + 1)",
        ) catch |err| {
            core.logJson(.{ .event = "crontask_sync_min_version_failed", .module = "crontask", .level = "error", .err = @errorName(err) });
        };
        return affected;
    }

    pub fn cleanupOldAuthTokens(self: *CrontaskPersistence) !usize {
        const sql = "DELETE FROM auth_tokens WHERE expire_time < NOW()";
        const affected = self.db.exec(sql) catch |err| {
            core.logJson(.{ .event = "crontask_cleanup_failed", .module = "crontask", .level = "error", .err = @errorName(err) });
            return err;
        };
        return affected;
    }

    /// Best-effort total depth across the well-known PGMQ queues.
    /// Returns 0 when the pgmq extension is unavailable.
    pub fn queueDepth(self: *CrontaskPersistence) usize {
        const sql = "SELECT COALESCE(SUM((pgmq.metrics('push_notification')).queue_length), 0) + COALESCE(SUM((pgmq.metrics('offline_push')).queue_length), 0)";
        const result = self.db.query(sql) catch return 0;
        defer {
            for (result.rows) |row| {
                for (row) |cell| core.getGlobalAllocator().free(cell);
                core.getGlobalAllocator().free(row);
            }
            core.getGlobalAllocator().free(result.rows);
        }
        if (result.row_count > 0 and result.rows[0].len > 0) {
            return std.fmt.parseInt(usize, result.rows[0][0], 10) catch 0;
        }
        return 0;
    }
};
