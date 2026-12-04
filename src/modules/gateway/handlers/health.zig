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
const db_mod = @import("../../db_postgres.zig");
const config_mod = @import("../../config.zig");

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
    if (!db_mod.isInitialized()) return helpers.sendFail(ctx, 503, "not ready");
    // `exec` rejects PGRES_TUPLES_OK, so probe with a real query and release
    // the result. `/ready` runs on every load-balancer probe.
    const result = db_mod.getClient().queryParams("SELECT 1", &.{}) catch {
        return helpers.sendFail(ctx, 503, "not ready");
    };
    const allocator = core.getAllocator();
    for (result.rows) |row| {
        for (row) |cell| allocator.free(cell);
        allocator.free(row);
    }
    allocator.free(result.rows);
    return helpers.sendOk(ctx, .{ .status = "ready" });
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
            return helpers.sendFail(ctx, 401, "Unauthorized");
        }
    }
    const body = try core.renderMetrics(ctx.arenaAlloc());
    ctx.status_code = 200;
    try ctx.setHeader("Content-Type", "text/plain; version=0.0.4");
    try ctx.response_body.appendSlice(ctx.arenaAlloc(), body);
    ctx.responded = true;
    ctx.arenaAlloc().free(body);
}
