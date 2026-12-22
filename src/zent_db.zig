//! zent ORM DB layer (Phase-0 pilot) — schema graph + pooled client holder.
//!
//! Mirrors the zmshop_zent integration pattern: a `ConnPool(PostgresDriver)`
//! feeds a typed zent client built from `zent_schemas.zig`. Persistence code
//! calls `getClient()` and uses the typed builders (`crud_helpers` sugar) so
//! new tables migrate off the hand-written SQL incrementally, coexisting
//! with the legacy `db_postgres` client on the same database.
//!
//! Concurrency: the client sits on a connection pool (one libpq connection
//! per borrowed operation). A single shared `PostgresDriver` would race the
//! wire protocol under concurrent handlers. `health_check_on_borrow` stays
//! off as a latency choice (no ping per borrow); a broken socket is marked
//! dead by the failing call (`ensureAlive`/`noteError`, zent #3) and evicted
//! on release.
//!
//! Config strings are duplicated at init: `[database]` values may be swapped
//! by config hot-reload, and the pool's async reconnect context must not
//! dangle.

const std = @import("std");
const zent = @import("zent");
const core = @import("core");
const schemas = @import("zent_schemas.zig");
const db_mod = @import("modules/db_postgres/service.zig");
const config_mod = @import("modules/config/api.zig");

const graph = zent.codegen.graph.buildGraph(schemas.all);
pub const ClientType = zent.codegen.client.Client(graph.types);
/// TypeInfo array consumed by `zent.codegen.deinitEntity` when freeing rows.
pub const schema_infos = graph.types;

const Pool = zent.sql_pool.ConnPool(zent.sql_postgres.PostgresDriver);
const RwPool = zent.sql_read_write_pool.ReadWritePool(zent.sql_postgres.PostgresDriver);

const ConnectCtx = struct {
    host: []u8,
    port: u16,
    dbname: []u8,
    user: []u8,
    password: []u8,
};

/// Optional streaming replica connection context: `PostgresDriver.connect`
/// takes a single libpq conninfo string (vs. `connectDb`'s keyword/value
/// arrays used for the primary). Duplicated at init so config hot-reload
/// cannot dangle the pool's reconnect context.
const ReplicaConnectCtx = struct {
    conninfo: []u8,
};

fn connectReplica(ctx: ?*anyopaque, alloc: std.mem.Allocator) anyerror!zent.sql_postgres.PostgresDriver {
    const c: *const ReplicaConnectCtx = @ptrCast(@alignCast(ctx.?));
    return zent.sql_postgres.PostgresDriver.connect(alloc, c.conninfo);
}

var g_pool: ?*Pool = null;
var g_connect_ctx: ?*ConnectCtx = null;
var g_client: ClientType = undefined;
var g_allocator: std.mem.Allocator = undefined;
var g_initialized = false;
/// zent's Prometheus bridge (v0.98.0+): borrow-wait histogram + error/queue
/// counters rendered by `prometheusText`. Global so pool callbacks keep a
/// stable context pointer.
var g_pool_metrics: zent.sql_pool_metrics.Bridge = .{};
/// Optional single streaming read replica (Phase 1a of the read-replica plan,
/// docs/zent-sharding-plan.md). All null/empty when `[database]
/// replica_conninfo` is unset (the default), so the primary-only path is
/// byte-for-byte the pre-replica behavior.
var g_replica_pool: ?*Pool = null;
var g_replica_connect_ctx: ?*ReplicaConnectCtx = null;
/// `ReadWritePool` borrows its `read_pools` slice — keep the backing array
/// global so the slice outlives `setupReplica`.
var g_replica_read_pools: [1]*Pool = undefined;
var g_rw: ?RwPool = null;
/// Separate bridge for the replica pool; primary metrics keep their existing
/// unlabeled `pool="zent"` series.
var g_replica_bridge: zent.sql_pool_metrics.Bridge = .{};

fn logReplicaInitFailed(err: anyerror, stage: []const u8) void {
    core.logJson(.{
        .event = "zent_replica_init_failed",
        .stage = stage,
        .err = @errorName(err),
    });
}

fn parseOnReplicaError(value: []const u8) zent.sql_read_write_pool.OnReplicaError {
    const trimmed = std.mem.trim(u8, value, " \t\r\n\"'");
    if (std.mem.eql(u8, trimmed, "fail")) return .fail;
    if (std.mem.eql(u8, trimmed, "retry_other_replica")) return .retry_other_replica;
    // "fallback_primary", empty, or unknown → safe default.
    return .fallback_primary;
}

/// Build the optional replica pool + ReadWritePool. Non-fatal: any failure
/// cleans up its partial allocations, logs `zent_replica_init_failed`, and
/// leaves the process on the primary-only path (`g_rw == null`).
fn setupReplica(allocator: std.mem.Allocator, primary_pool: *Pool, max_connections: u32) void {
    const db_cfg = config_mod.getConfig().database;
    if (db_cfg.replica_conninfo.len == 0) return;

    const rctx = allocator.create(ReplicaConnectCtx) catch |err| {
        logReplicaInitFailed(err, "connect_ctx");
        return;
    };
    const conninfo = allocator.dupe(u8, db_cfg.replica_conninfo) catch |err| {
        allocator.destroy(rctx);
        logReplicaInitFailed(err, "conninfo");
        return;
    };
    rctx.* = .{ .conninfo = conninfo };

    const rpool = allocator.create(Pool) catch |err| {
        allocator.free(rctx.conninfo);
        allocator.destroy(rctx);
        logReplicaInitFailed(err, "pool");
        return;
    };
    rpool.* = Pool.init(allocator, .{
        .min_connections = 1,
        .max_connections = max_connections,
        .health_check_on_borrow = false,
        // Same defaults/policy as the primary pool: statement_cache and
        // reset_session_on_release stay at zent v0.99.5 defaults; queue up to
        // 2 s on saturation; same connect retry budget.
        .max_wait_ms = 2000,
        .connect_ctx = rctx,
        .connectCtx = connectReplica,
        .max_retries = 4,
        .retry_backoff_ms = 5,
        .metrics = g_replica_bridge.metrics(Pool.Metrics),
    }) catch |err| {
        allocator.destroy(rpool);
        allocator.free(rctx.conninfo);
        allocator.destroy(rctx);
        logReplicaInitFailed(err, "pool_init");
        return;
    };

    g_replica_read_pools[0] = rpool;
    g_rw = RwPool.init(allocator, primary_pool, g_replica_read_pools[0..], .{
        .sticky_ms = db_cfg.replica_sticky_ms,
        .lsn_wait_ms = db_cfg.replica_lsn_wait_ms,
        .on_replica_error = parseOnReplicaError(db_cfg.replica_on_error),
    }) catch |err| {
        g_replica_read_pools[0] = undefined;
        rpool.deinit();
        allocator.destroy(rpool);
        allocator.free(rctx.conninfo);
        allocator.destroy(rctx);
        logReplicaInitFailed(err, "read_write_pool");
        return;
    };
    g_replica_pool = rpool;
    g_replica_connect_ctx = rctx;
    core.logJson(.{
        .event = "zent_replica_ready",
        .sticky_ms = db_cfg.replica_sticky_ms,
        .lsn_wait_ms = db_cfg.replica_lsn_wait_ms,
        .on_error = @tagName(parseOnReplicaError(db_cfg.replica_on_error)),
    });
}

pub fn init(
    allocator: std.mem.Allocator,
    host: []const u8,
    port: u16,
    dbname: []const u8,
    user: []const u8,
    password: []const u8,
) !void {
    if (g_initialized) return;

    const connect_ctx = try allocator.create(ConnectCtx);
    errdefer allocator.destroy(connect_ctx);
    connect_ctx.* = .{
        .host = try allocator.dupe(u8, host),
        .port = port,
        .dbname = try allocator.dupe(u8, dbname),
        .user = try allocator.dupe(u8, user),
        .password = try allocator.dupe(u8, password),
    };
    errdefer {
        allocator.free(connect_ctx.host);
        allocator.free(connect_ctx.dbname);
        allocator.free(connect_ctx.user);
        allocator.free(connect_ctx.password);
    }

    const pool = try allocator.create(Pool);
    errdefer allocator.destroy(pool);
    // The zent pool serves auth-token lookups on the hot path. Four
    // connections answered ~700 req/s with PoolExhausted 503s under 20
    // concurrent senders. Keep it a quarter of the legacy pool and cap it:
    // total per instance = max_conns + zent_max, which must stay below
    // PostgreSQL max_connections / replica count.
    const cfg_max = config_mod.getConfig().database.max_conns;
    const zent_max: u32 = @min(@max(cfg_max / 2, 8), 16);
    pool.* = try Pool.init(allocator, .{
        .min_connections = 1,
        .max_connections = zent_max,
        .health_check_on_borrow = false,
        // zent v0.99.5 defaults kept: `statement_cache = true` (pooled
        // handles reuse prepared statements) and `reset_session_on_release =
        // true` (session GUCs / temp objects / advisory locks cleared on
        // release; measured ~6% HTTP send overhead, worth the safety).
        // Queue instead of failing fast when every zent connection is lent out:
        // 30 concurrent senders against a 12-slot write pool used to return
        // `PoolExhausted` (10016) for ~11% of requests. 2 s is a request-level
        // bound; a caller that cannot get a slot by then still gets a 503.
        .max_wait_ms = 2000,
        .connect_ctx = connect_ctx,
        .connectCtx = struct {
            fn f(ctx: ?*anyopaque, a: std.mem.Allocator) anyerror!zent.sql_postgres.PostgresDriver {
                const c: *const ConnectCtx = @ptrCast(@alignCast(ctx.?));
                return zent.sql_postgres.PostgresDriver.connectDb(a, c.host, c.port, c.dbname, c.user, c.password);
            }
        }.f,
        .max_retries = 4,
        .retry_backoff_ms = 5,
        .metrics = g_pool_metrics.metrics(Pool.Metrics),
    });
    errdefer pool.deinit();

    g_pool = pool;
    g_connect_ctx = connect_ctx;
    g_client = zent.codegen.client.makeClient(graph.types, allocator, pool.asDriver());
    g_allocator = allocator;
    g_initialized = true;
    // Optional read replica (Phase 1a). Self-contained and non-fatal: on any
    // failure the helper logs and cleans up, leaving the primary-only path.
    setupReplica(allocator, pool, zent_max);
}

/// Legacy-executor adapter: wraps a zent Driver behind the db_postgres
/// executor interface (queryParams/execParams/query) so persistence code
/// written for `*PostgresClient` / `*db_mod.Tx` runs unmodified on the zent
/// pool — inside a TxClient transaction this keeps multi-statement atomicity
/// on one connection while the SQL migrates to typed builders incrementally.
///
/// Result strings are duplicated into `alloc` (the caller's free loops own
/// them) — the zent Rows backing memory dies at rows.deinit(), and handing
/// out borrowed spans would recreate the Phase 60 use-after-free class.
pub const LegacyExecAdapter = struct {
    // sql_driver.Tx and Driver share the query/exec surface; the adapter
    // serves the transaction path, so it binds the Tx handle.
    drv: zent.sql_driver.Tx,
    alloc: std.mem.Allocator,

    fn toValue(p: db_mod.QueryParam) zent.sql.Value {
        return switch (p) {
            .string => |v| .{ .string = v },
            .int, .bigint => |v| .{ .int = v },
            .smallint => |v| .{ .int = v },
            .bool => |v| .{ .bool = v },
            // No caller in the zent-tx slice passes arrays; fail loud rather
            // than silently writing NULL through the adapter.
            .string_array => @panic("string_array unsupported through LegacyExecAdapter"),
            .null => .null,
        };
    }

    fn rowsToResult(self: *const LegacyExecAdapter, rows: *zent.sql_driver.Rows) !db_mod.QueryResult {
        var list = std.ArrayList([]const []const u8).empty;
        errdefer {
            for (list.items) |row| {
                for (row) |cell| self.alloc.free(cell);
                self.alloc.free(row);
            }
            list.deinit(self.alloc);
        }
        while (rows.next()) |row| {
            const n = row.columnCount();
            const cells = try self.alloc.alloc([]const u8, n);
            errdefer self.alloc.free(cells);
            for (0..n) |i| {
                const text = row.getText(i) orelse "";
                cells[i] = try self.alloc.dupe(u8, text);
            }
            try list.append(self.alloc, cells);
        }
        if (rows.nextError()) |err| return err;
        const row_count = list.items.len;
        return db_mod.QueryResult{
            .rows = try list.toOwnedSlice(self.alloc),
            .row_count = row_count,
            .affected_rows = 0,
        };
    }

    pub fn queryParams(self: *const LegacyExecAdapter, sql_text: []const u8, params: []const db_mod.QueryParam) !db_mod.QueryResult {
        const values = try self.alloc.alloc(zent.sql.Value, params.len);
        defer self.alloc.free(values);
        for (params, 0..) |p, i| values[i] = toValue(p);
        var rows = try self.drv.query(sql_text, values);
        defer rows.deinit();
        return rowsToResult(self, &rows);
    }

    pub fn execParams(self: *const LegacyExecAdapter, sql_text: []const u8, params: []const db_mod.QueryParam) !usize {
        const values = try self.alloc.alloc(zent.sql.Value, params.len);
        defer self.alloc.free(values);
        for (params, 0..) |p, i| values[i] = toValue(p);
        const res = try self.drv.exec(sql_text, values);
        return res.rows_affected;
    }

    pub fn query(self: *const LegacyExecAdapter, sql_text: []const u8) !db_mod.QueryResult {
        var rows = try self.drv.query(sql_text, &.{});
        defer rows.deinit();
        return rowsToResult(self, &rows);
    }

    pub fn exec(self: *const LegacyExecAdapter, sql_text: []const u8) !usize {
        const res = try self.drv.exec(sql_text, &.{});
        return res.rows_affected;
    }
};

/// TxClient view for the zent transaction channel (sendInTx slice).
pub const TxClientType = zent.codegen.client.TxClient(schema_infos);

pub fn deinit() void {
    if (!g_initialized) return;
    if (g_rw) |*rw| {
        rw.deinit();
        g_rw = null;
    }
    if (g_replica_pool) |rp| {
        rp.deinit();
        g_allocator.destroy(rp);
        g_replica_pool = null;
    }
    if (g_replica_connect_ctx) |c| {
        g_allocator.free(c.conninfo);
        g_allocator.destroy(c);
        g_replica_connect_ctx = null;
    }
    g_replica_read_pools = undefined;
    g_replica_bridge = .{};
    g_pool.?.deinit();
    g_allocator.destroy(g_pool.?);
    const c = g_connect_ctx.?;
    g_allocator.free(c.host);
    g_allocator.free(c.dbname);
    g_allocator.free(c.user);
    g_allocator.free(c.password);
    g_allocator.destroy(c);
    g_pool = null;
    g_connect_ctx = null;
    g_pool_metrics = .{};
    g_initialized = false;
}

/// Prometheus text for the zent pool (gauges + borrow-wait histogram). Empty
/// when the ORM layer is not initialized. Caller owns the returned slice.
pub fn prometheusText(allocator: std.mem.Allocator) ![]u8 {
    if (!g_initialized) return allocator.dupe(u8, "");
    var aw: std.Io.Writer.Allocating = .init(allocator);
    errdefer aw.deinit();
    try g_pool_metrics.writePrometheus(&aw.writer, "zent", g_pool.?.stats());
    if (g_replica_pool) |rp| {
        // Labeled scrape (zent issue #7): role/replica distinguish the replica
        // pool's series from the primary's unlabeled `pool="zent"` series.
        try g_replica_bridge.writePrometheusLabeled(&aw.writer, .{
            .pool = "zent_replica",
            .role = "replica",
            .replica = 0,
        }, rp.stats());
    }
    return aw.toOwnedSlice();
}

pub fn getClient() ?*ClientType {
    return if (g_initialized) &g_client else null;
}

/// Pooled driver view (borrows/releases per op) for raw `sql_scan` DTO
/// queries — the pattern used to migrate hand-written row parsing while
/// keeping the SQL itself (see docs/zent-migration.md).
pub fn getDriver() ?zent.sql_driver.Driver {
    return if (g_initialized) g_pool.?.asDriver() else null;
}

/// Read-side driver for replica-aware callers. With a replica configured this
/// routes through `ReadWritePool.read()`: replica outside the sticky window,
/// primary inside it (or on fallback policy when all replicas are unhealthy),
/// and `error.ReplicaUnavailable` under the `.fail` policy. Without a replica
/// it returns the primary driver, identical to `getDriver()`. Null when the
/// ORM layer is not initialized.
pub fn getReadDriver() error{ReplicaUnavailable}!?zent.sql_driver.Driver {
    if (!g_initialized) return null;
    if (g_rw) |*rw| return try rw.read();
    return g_pool.?.asDriver();
}

/// Mark that a write happened on the primary: subsequent `read()` calls stick
/// to the primary for `replica_sticky_ms` and (when `replica_lsn_wait_ms > 0`)
/// record the primary WAL replay position for replica catch-up waits. No-op
/// when no replica is configured.
pub fn noteWrite() void {
    if (g_rw) |*rw| rw.noteWrite();
}

/// True when the optional read replica is configured and its `ReadWritePool`
/// initialized successfully.
pub fn replicaEnabled() bool {
    return g_rw != null;
}

pub fn getAllocator() std.mem.Allocator {
    return g_allocator;
}

/// Free one zent-owned row (string fields allocated by the client allocator).
pub fn deinitRow(comptime info: zent.codegen.graph.TypeInfo, row: anytype) void {
    zent.codegen.deinitEntity(schema_infos, info, row, getAllocator());
}
