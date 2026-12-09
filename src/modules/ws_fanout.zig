//! Cross-replica WebSocket fanout.
//!
//! Two transports, selected by `[cluster] fanout`:
//!
//!   * `"postgres"` (default) — `LISTEN/NOTIFY` on channel `zim_ws_push`. A
//!     message handled by replica A is pushed locally to every receiver that
//!     is connected to A. Receivers connected to other replicas are published
//!     as a compact notification (`origin`, conversation, server message ID,
//!     user IDs); every replica listens and pushes to the IDs it actually
//!     holds. PostgreSQL caps a NOTIFY payload at 8000 bytes, so user IDs are
//!     chunked and the message body is re-read from `messages` by
//!     `server_msg_id` on the receiving replica instead of travelling in the
//!     notification.
//!   * `"zmodu"` — zmodu's `DistributedEventBus` over TCP (see
//!     `ws_fanout_zmodu.zig` and `docs/zmodu-cluster-evaluation.md`). The body
//!     travels inline (1 MiB frame cap), so the receiving replica does no DB
//!     read; the sender pays one write per peer instead of one `pg_notify`.
//!
//! With no fanout (single replica), `onMessageSent` simply pushes locally as
//! before.

const std = @import("std");
const core = @import("core");
const zmodu = @import("zmodu");
const c = @import("libpq");
const config_mod = @import("config.zig");
const db_mod = @import("db_postgres.zig");
const ws = @import("websocket.zig");
const sdkws = @import("sdkws");
const zmodu_fanout = @import("ws_fanout_zmodu.zig");

pub const info = zmodu.api.Module{
    .name = "ws_fanout",
    .description = "Cross-replica WebSocket push (PostgreSQL LISTEN/NOTIFY or zmodu bus)",
    .dependencies = &.{ "db_postgres", "websocket", "config" },
};

const channel = "zim_ws_push";
/// 120 IDs × ~40 bytes keeps a notification comfortably under 8 KB.
const users_per_notify = 120;

const Mode = enum { postgres, zmodu };

var g_mode: Mode = .postgres;
var g_thread: ?std.Thread = null;
var g_running = std.atomic.Value(bool).init(false);
var g_enabled: bool = false;
var g_instance_id: []u8 = &.{};

pub fn init() !void {
    const allocator = core.getAllocator();
    const cfg = config_mod.getConfig();
    if (cfg.gateway.instance_id.len > 0) {
        g_instance_id = try allocator.dupe(u8, cfg.gateway.instance_id);
    } else {
        var bytes: [8]u8 = undefined;
        core.secureRandomBytes(&bytes);
        const hex = std.fmt.bytesToHex(bytes, .lower);
        g_instance_id = try std.fmt.allocPrint(allocator, "zim-{s}", .{hex});
    }

    if (std.mem.eql(u8, cfg.cluster.fanout, "zmodu")) {
        // Prototype transport: on any init failure fall through to PostgreSQL
        // rather than running with no cross-replica delivery at all.
        zmodu_fanout.init(allocator, cfg) catch |err| {
            core.logJson(.{
                .event = "ws_fanout_zmodu_init_failed",
                .module = "ws_fanout",
                .level = "warn",
                .err = @errorName(err),
                .fallback = "postgres",
            });
            return initPostgres();
        };
        g_mode = .zmodu;
        g_enabled = true;
        return;
    }
    if (!std.mem.eql(u8, cfg.cluster.fanout, "postgres") and cfg.cluster.fanout.len > 0) {
        core.logJson(.{
            .event = "ws_fanout_unknown_transport",
            .module = "ws_fanout",
            .level = "warn",
            .requested = cfg.cluster.fanout,
            .using = "postgres",
        });
    }
    return initPostgres();
}

fn initPostgres() !void {
    if (!db_mod.isInitialized()) return;
    g_running.store(true, .release);
    g_thread = std.Thread.spawn(.{}, worker, .{}) catch |err| {
        core.logJson(.{ .event = "ws_fanout_start_failed", .module = "ws_fanout", .level = "warn", .err = @errorName(err) });
        g_running.store(false, .release);
        return;
    };
    g_enabled = true;
    core.logJson(.{ .event = "ws_fanout_ready", .instance = g_instance_id, .channel = channel });
}

pub fn deinit() void {
    g_enabled = false;
    g_mode = .postgres;
    zmodu_fanout.deinit();
    if (g_thread) |t| {
        g_running.store(false, .release);
        t.join();
        g_thread = null;
    }
    if (g_instance_id.len > 0) core.getAllocator().free(g_instance_id);
    g_instance_id = &.{};
}

pub fn isEnabled() bool {
    return g_enabled;
}

/// Transport-specific Prometheus text (currently the zmodu outbox drop
/// counter; the LISTEN/NOTIFY path has no queue). Caller owns the slice.
pub fn prometheusText(allocator: std.mem.Allocator) ![]u8 {
    if (g_mode == .zmodu) return zmodu_fanout.prometheusText(allocator);
    return allocator.dupe(u8, "");
}

/// Publish to peers. `user_ids` must contain only receivers this replica did
/// NOT push to locally.
///
/// `msg` is the message body when the caller has one: the zmodu transport
/// carries it inline (no DB read on the receiving replica), the PostgreSQL
/// transport ignores it because a NOTIFY payload is capped at 8 KB.
pub fn publishMessage(conversation_id: []const u8, server_msg_id: []const u8, user_ids: []const []const u8, msg: ?sdkws.MsgData) void {
    if (g_mode == .zmodu) {
        zmodu_fanout.publishMessage(conversation_id, server_msg_id, user_ids, msg);
        return;
    }
    publishMessageKind(conversation_id, server_msg_id, user_ids, msg, false);
}

pub fn publishNotification(conversation_id: []const u8, server_msg_id: []const u8, user_ids: []const []const u8, msg: ?sdkws.MsgData) void {
    if (g_mode == .zmodu) {
        zmodu_fanout.publishNotification(conversation_id, server_msg_id, user_ids, msg);
        return;
    }
    publishMessageKind(conversation_id, server_msg_id, user_ids, msg, true);
}

fn publishMessageKind(conversation_id: []const u8, server_msg_id: []const u8, user_ids: []const []const u8, msg: ?sdkws.MsgData, notification: bool) void {
    _ = msg; // The NOTIFY payload cannot carry the body (8 KB cap).
    if (!g_enabled or user_ids.len == 0) return;
    var start: usize = 0;
    while (start < user_ids.len) : (start += users_per_notify) {
        const end = @min(start + users_per_notify, user_ids.len);
        publishOne(.{
            .o = g_instance_id,
            .c = conversation_id,
            .s = server_msg_id,
            .n = notification,
            .u = user_ids[start..end],
        });
    }
}

pub fn publishKick(user_ids: []const []const u8) void {
    if (!g_enabled or user_ids.len == 0) return;
    if (g_mode == .zmodu) {
        zmodu_fanout.publishKick(user_ids);
        return;
    }
    var start: usize = 0;
    while (start < user_ids.len) : (start += users_per_notify) {
        const end = @min(start + users_per_notify, user_ids.len);
        publishOne(.{
            .o = g_instance_id,
            .k = "kick",
            .u = user_ids[start..end],
        });
    }
}

const Payload = struct {
    o: []const u8 = "",
    k: []const u8 = "",
    c: []const u8 = "",
    s: []const u8 = "",
    /// Notification messages go through `notificationMsgs` on the client.
    n: bool = false,
    u: []const []const u8 = &.{},
};

fn publishOne(payload: Payload) void {
    const allocator = core.getAllocator();
    const json = std.json.Stringify.valueAlloc(allocator, payload, .{}) catch return;
    defer allocator.free(json);
    // `pg_notify` is a SELECT (PGRES_TUPLES_OK); `execParams` only accepts
    // PGRES_COMMAND_OK, so the old call failed silently and cross-replica
    // fanout never fired. Use the query path and release the row.
    const result = db_mod.getClient().queryParams("SELECT pg_notify('zim_ws_push', $1)", &.{.{ .string = json }}) catch |err| {
        core.logJson(.{ .event = "ws_fanout_publish_failed", .module = "ws_fanout", .level = "warn", .err = @errorName(err) });
        return;
    };
    for (result.rows) |row| {
        for (row) |cell| allocator.free(cell);
        allocator.free(row);
    }
    allocator.free(result.rows);
}

fn worker() void {
    const allocator = core.getAllocator();
    while (g_running.load(.acquire)) {
        const conn_str = db_mod.getConnString();
        const conn_z = dupZ(allocator, conn_str) catch return;
        defer allocator.free(conn_z);
        const conn = c.PQconnectdb(conn_z.ptr) orelse {
            sleepMs(2000);
            continue;
        };
        defer c.PQfinish(conn);
        if (c.PQstatus(conn) != c.CONNECTION_OK) {
            sleepMs(2000);
            continue;
        }
        if (!execOk(conn, "LISTEN " ++ channel)) {
            sleepMs(2000);
            continue;
        }
        core.logJson(.{ .event = "ws_fanout_listening", .instance = g_instance_id });

        const fd = c.PQsocket(conn);
        while (g_running.load(.acquire)) {
            var pfd = [_]std.posix.pollfd{.{ .fd = fd, .events = std.posix.POLL.IN, .revents = 0 }};
            _ = std.posix.poll(&pfd, 1000) catch break;
            if (c.PQconsumeInput(conn) == 0) break;
            var notified = false;
            while (true) {
                const note = c.PQnotifies(conn);
                if (note == null) break;
                notified = true;
                if (note[0].extra != null) handleNotification(std.mem.span(note[0].extra));
                c.PQfreemem(note);
            }
            if (notified and c.PQstatus(conn) != c.CONNECTION_OK) break;
        }
        core.logJson(.{ .event = "ws_fanout_disconnected", .instance = g_instance_id });
    }
}

fn execOk(conn: *c.PGconn, sql: [*:0]const u8) bool {
    const res = c.PQexec(conn, sql) orelse return false;
    defer c.PQclear(res);
    return c.PQresultStatus(res) == c.PGRES_COMMAND_OK;
}

fn handleNotification(payload: []const u8) void {
    var arena = std.heap.ArenaAllocator.init(core.getAllocator());
    defer arena.deinit();
    const allocator = arena.allocator();

    const parsed = std.json.parseFromSlice(Payload, allocator, payload, .{}) catch return;
    defer parsed.deinit();
    const note = parsed.value;
    if (note.o.len > 0 and std.mem.eql(u8, note.o, g_instance_id)) return;

    if (std.mem.eql(u8, note.k, "kick")) {
        for (note.u) |user| ws.kickUser(user, "kicked by administrator");
        return;
    }
    if (note.s.len == 0 or note.u.len == 0) return;

    // Presence gate before the body read: a replica that holds none of the
    // recipients has nothing to push, so it must not pay the `messages` lookup.
    // In a 3-replica cluster with an offline receiver this removes the two
    // per-message lookups the fanout used to do on the other replicas; the
    // sender still emits one NOTIFY, which is the only remaining cost.
    var any_local = false;
    for (note.u) |user| {
        if (ws.hasLocalClient(user)) {
            any_local = true;
            break;
        }
    }
    if (!any_local) return;

    const result = db_mod.getClient().queryParams(
        "SELECT sender_id, receiver_id, group_id, client_msg_id, server_msg_id, content, seq, send_time, content_type, session_type " ++
            "FROM messages WHERE server_msg_id = $1 LIMIT 1",
        &.{.{ .string = note.s }},
    ) catch return;
    defer freeRows(result);
    if (result.rows.len == 0) return;
    const row = result.rows[0];
    if (row.len < 10) return;

    const msg = sdkws.MsgData{
        .send_id = row[0],
        .recv_id = row[1],
        .group_id = row[2],
        .client_msg_id = row[3],
        .server_msg_id = row[4],
        .content = row[5],
        .seq = std.fmt.parseInt(i64, row[6], 10) catch 0,
        .send_time = std.fmt.parseInt(i64, row[7], 10) catch 0,
        .content_type = std.fmt.parseInt(i32, row[8], 10) catch 0,
        .session_type = std.fmt.parseInt(i32, row[9], 10) catch 0,
    };
    for (note.u) |user| {
        if (!ws.hasLocalClient(user)) continue;
        if (note.n) {
            ws.pushNotificationProtobuf(user, note.c, msg);
        } else {
            ws.pushMsgProtobuf(user, note.c, msg);
        }
    }
}

fn freeRows(result: db_mod.QueryResult) void {
    const allocator = core.getAllocator();
    for (result.rows) |row| {
        for (row) |cell| allocator.free(cell);
        allocator.free(row);
    }
    allocator.free(result.rows);
}

fn sleepMs(ms: u64) void {
    std.Io.sleep(core.getIo(), .{ .nanoseconds = ms * 1_000_000 }, .real) catch {};
}

fn dupZ(allocator: std.mem.Allocator, s: []const u8) ![:0]u8 {
    const out = try allocator.allocSentinel(u8, s.len, 0);
    @memcpy(out[0..s.len], s);
    return out;
}

test "notification without a local recipient skips the body read" {
    // The presence gate must return before the `messages` lookup. No websocket
    // module and no database are initialized here: if the gate regresses, the
    // `db_mod.getClient()` call below panics instead of silently reading a
    // message for a user this replica does not hold.
    const allocator = std.testing.allocator;
    try core.init(allocator, std.testing.io);
    defer core.deinit();

    handleNotification("{\"o\":\"other-instance\",\"s\":\"msg-1\",\"u\":[\"nobody\"]}");
}
