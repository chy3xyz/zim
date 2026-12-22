// Domain handlers split from gateway/handlers.zig.
// Handler bodies are verbatim copies; routes live in ../handlers.zig.
// File: health.zig

const std = @import("std");
const core = @import("core");
const zmodu = @import("zmodu");
const http = zmodu.http;
const gw_root = @import("../root.zig");
const GatewayRoutes = @import("../handlers.zig").GatewayRoutes;
const helpers = @import("helpers.zig");
const db_mod = @import("../../db_postgres/service.zig");
const config_mod = @import("../../config/api.zig");
const zent_db = @import("../../../zent_db.zig");
const ws_fanout = @import("../../ws_fanout/api.zig");

pub fn handleHealth(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const json = try gw_root.healthJson(ctx.arenaAlloc());
    ctx.status_code = 200;
    try ctx.setHeader("Content-Type", "application/json");
    try ctx.response_body.appendSlice(ctx.arenaAlloc(), json);
    ctx.responded = true;
    ctx.arenaAlloc().free(json);
}

pub fn handleLive(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    return helpers.sendOk(ctx, .{ .status = "ok" });
}

/// Readiness: the process is up *and* PostgreSQL answers. A load balancer should
/// only route traffic to instances that pass this.
pub fn handleReady(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    if (!db_mod.isInitialized()) return sendNotReady(ctx);
    // `exec` rejects PGRES_TUPLES_OK, so probe with a real query and release
    // the result. `/ready` runs on every load-balancer probe.
    const result = db_mod.getClient().queryParams("SELECT 1", &.{}) catch {
        return sendNotReady(ctx);
    };
    const allocator = core.getAllocator();
    for (result.rows) |row| {
        for (row) |cell| allocator.free(cell);
        allocator.free(row);
    }
    allocator.free(result.rows);
    // The auth-token path runs on the zent pool, so a legacy-only probe can
    // report ready while every login fails. Probe with `exec`, not `ping`:
    // exec runs `ensureAlive`, so a stale pooled connection is marked dead and
    // evicted on the failed probe instead of being recycled (zent#3).
    if (zent_db.getDriver()) |drv| {
        _ = drv.exec("SELECT 1", &.{}) catch {
            return sendNotReady(ctx);
        };
    }
    return helpers.sendOk(ctx, .{ .status = "ready" });
}

/// Probes must fail with a real HTTP 503: a load balancer / Kubernetes
/// readinessProbe / nginx `proxy_next_upstream` reads the status line, not the
/// OpenIM `{errCode}` envelope. `helpers.sendFail` always answers HTTP 200 for
/// API compatibility, so readiness cannot use it.
fn sendNotReady(ctx: *http.Context) !void {
    try ctx.jsonStruct(503, .{ .errCode = 503, .errMsg = "not ready", .data = null });
}

pub fn handlePrometheusMetrics(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    // Scrape endpoints leak operational detail; require a bearer token when
    // one is configured (default in production configs).
    const expected = config_mod.getConfig().metrics.token;
    if (expected.len > 0) {
        var provided: []const u8 = "";
        if (ctx.header("authorization")) |h| {
            if (std.ascii.startsWithIgnoreCase(h, "Bearer ")) provided = h[7..];
        }
        if (provided.len == 0) provided = ctx.queryParam("token") orelse "";
        if (!core.secretEquals(provided, expected)) {
            try ctx.setHeader("WWW-Authenticate", "Bearer");
            // Real 401: the OpenIM envelope helper answers HTTP 200, which a
            // Prometheus scrape would accept and try to parse as metrics.
            return ctx.jsonStruct(401, .{ .errCode = 401, .errMsg = "Unauthorized", .data = null });
        }
    }
    const allocator = ctx.arenaAlloc();
    const body = try core.renderMetrics(allocator);
    defer allocator.free(body);
    ctx.status_code = 200;
    try ctx.setHeader("Content-Type", "text/plain; version=0.0.4");
    try ctx.response_body.appendSlice(allocator, body);

    // zent pool and zmodu bus counters live in their own registries; append
    // their exposition instead of duplicating the counters in core.
    const fanout_text = ws_fanout.prometheusText(allocator) catch null;
    if (fanout_text) |text| {
        defer allocator.free(text);
        try ctx.response_body.appendSlice(allocator, text);
    }
    if (zent_db.getDriver() != null) {
        const zent_text = try zent_db.prometheusText(allocator);
        defer allocator.free(zent_text);
        try ctx.response_body.appendSlice(allocator, zent_text);
    }
    ctx.responded = true;
}
