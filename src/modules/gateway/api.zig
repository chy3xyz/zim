const std = @import("std");
const core = @import("core");
const zmodu = @import("zmodu");
const auth_mod = @import("../auth/api.zig");
const config_mod = @import("../config/api.zig");
const gw_root = @import("root.zig");
const h = @import("handlers.zig");

// Re-export public API
pub const GatewayRoutes = h.GatewayRoutes;

const http = zmodu.http;

var g_server: ?http.Server = null;
var g_server_thread: ?std.Thread = null;
var g_catalog: ?http.RouteCatalog = null;
var g_slot: http.CatalogSlot = .{};

const AppState = struct {
    gateway: h.GatewayRoutes.State,
};
var g_app_state: ?AppState = null;

pub fn deinit() void {
    // Stop the accept loop first so the background thread can exit, then join.
    if (g_server) |*srv| srv.stop();
    if (g_server_thread) |t| t.join();
    g_server_thread = null;
    if (g_server) |*srv| {
        srv.deinit();
    }
    g_server = null;
    // g_slot owns the catalog (set() takes ownership); free it exactly once.
    g_slot.deinit();
    g_catalog = null;
    if (g_registered_paths_init) {
        g_registered_paths.deinit();
        g_registered_paths_init = false;
    }
    g_app_state = null;
    gw_root.deinit();
}

// ============================================================
// HTTP transport — zmodu http.Server + ComptimeRouter
// Handlers + route table live in gateway/handlers.zig.
// ============================================================

/// Routes per-request allocations to the connection arena so service results
/// (via `core.serviceAllocator()`) are reclaimed when the request ends.
pub fn requestArenaMiddleware(ctx: *http.Context, next: http.HandlerFn, _: ?*anyopaque) anyerror!void {
    core.setRequestAllocator(ctx.arenaAlloc());
    defer core.setRequestAllocator(null);
    // Correlation ID: honour an upstream proxy's value, otherwise mint one.
    // Echoed to the client and carried in the access log so a trace can be
    // followed through nginx → zim → PostgreSQL slow-query logs.
    const request_id: []const u8 = blk: {
        if (ctx.header("x-request-id")) |incoming| {
            if (incoming.len > 0) break :blk ctx.arenaAlloc().dupe(u8, incoming[0..@min(incoming.len, 128)]) catch "";
        }
        var bytes: [8]u8 = undefined;
        core.secureRandomBytes(&bytes);
        const hex = std.fmt.bytesToHex(bytes, .lower);
        break :blk std.fmt.allocPrint(ctx.arenaAlloc(), "{s}", .{hex}) catch "";
    };
    if (request_id.len > 0) {
        ctx.setHeader("X-Request-ID", request_id) catch {};
        // Context.attributes owns its keys (deinit frees them): a string
        // literal here is a free() of static memory and crashes.
        const key = ctx.arenaAlloc().dupe(u8, "request_id") catch "";
        if (key.len > 0) ctx.attributes.put(key, request_id) catch {};
    }
    const start_ms = zmodu.time.monotonicNowMilliseconds();
    defer {
        const elapsed_ms = zmodu.time.monotonicNowMilliseconds() - start_ms;
        core.metricHttpDuration(@as(f64, @floatFromInt(elapsed_ms)) / 1000.0);
        // Structured access log — one readable JSON line per request.
        core.logJson(.{
            .event = "http_request",
            .method = @tagName(ctx.method),
            .path = ctx.path,
            .status = ctx.status_code,
            .duration_ms = elapsed_ms,
            .request_id = ctx.attributes.get("request_id") orelse "",
        });
    }
    // Per-module bulkhead (RuntimeOptions.max_concurrent) — reject when full
    if (core.getModuleRuntime("gateway")) |rt| {
        if (!rt.tryEnter()) {
            return h.sendFail(ctx, 503, "Server Busy");
        }
        defer rt.release();
    }
    return next(ctx);
}

/// True when the CORS config is the default wildcard (empty or "*").
pub fn corsAllowlistIsWildcard(allowlist_csv: []const u8) bool {
    const trimmed = std.mem.trim(u8, allowlist_csv, " \t\r\n");
    return trimmed.len == 0 or std.mem.eql(u8, trimmed, "*");
}

fn corsEntryMatches(allowlist_csv: []const u8, origin: []const u8) bool {
    var it = std.mem.splitScalar(u8, allowlist_csv, ',');
    while (it.next()) |raw| {
        const entry = std.mem.trim(u8, raw, " \t\r\n");
        if (entry.len == 0) continue;
        if (std.ascii.eqlIgnoreCase(entry, origin)) return true;
    }
    return false;
}

/// Whether `origin` is allowed under the configured allowlist / wildcard.
pub fn corsOriginAllowed(allowlist_csv: []const u8, origin: []const u8) bool {
    if (corsAllowlistIsWildcard(allowlist_csv)) return true;
    return corsEntryMatches(allowlist_csv, origin);
}

pub fn corsMiddleware(ctx: *http.Context, next: http.HandlerFn, _: ?*anyopaque) anyerror!void {
    core.metricHttpRequest();
    const allowlist = config_mod.getConfig().gateway.cors_origins;
    const wildcard = corsAllowlistIsWildcard(allowlist);
    const req_origin = ctx.header("origin");
    var origin_allowed = wildcard;
    if (wildcard) {
        try ctx.setHeader("Access-Control-Allow-Origin", "*");
    } else {
        // Cache correctness for a per-origin ACAO response.
        try ctx.setHeader("Vary", "Origin");
        if (req_origin) |org| {
            if (corsEntryMatches(allowlist, org)) {
                const owned = try ctx.arenaAlloc().dupe(u8, org);
                try ctx.setHeader("Access-Control-Allow-Origin", owned);
                origin_allowed = true;
            }
        }
    }
    try ctx.setHeader("Access-Control-Allow-Methods", "GET, POST, PUT, DELETE, OPTIONS");
    // JSON API server: deny all browser content loading by default.
    try ctx.setHeader("Content-Security-Policy", "default-src 'none'");
    // Echo the preflight-requested headers so any SDK custom header (e.g.
    // OpenIM's `operationid`) passes CORS without per-header whitelisting.
    const allow_headers = ctx.header("access-control-request-headers") orelse
        "Content-Type, Authorization, token, operationid";
    try ctx.setHeader("Access-Control-Allow-Headers", allow_headers);
    try ctx.setHeader("Access-Control-Max-Age", "86400");
    if (ctx.method == .OPTIONS) {
        if (!origin_allowed) {
            ctx.status_code = 403;
            ctx.responded = true;
            return;
        }
        ctx.status_code = 204;
        ctx.responded = true;
        return;
    }
    return next(ctx);
}

pub fn jwtAuthMiddleware(ctx: *http.Context, next: http.HandlerFn, _: ?*anyopaque) anyerror!void {
    // Unknown paths -> 404 (matches the legacy router behavior)
    if (g_registered_paths.get(ctx.path) == null) {
        return h.sendFail(ctx, 404, "Not Found");
    }
    if (h.isPublicPathForMethod(ctx.path, ctx.method)) return next(ctx);
    const token = h.getBearerToken(ctx) orelse {
        return h.sendFail(ctx, 401, "Unauthorized");
    };
    const token_info = auth_mod.parseToken(token) catch |err| {
        return switch (err) {
            error.InvalidToken => h.sendFail(ctx, 401, "Unauthorized"),
            else => h.sendFail(ctx, 503, "Service Unavailable"),
        };
    };
    // Cache the verified caller for handlers on this request: without it
    // helpers.getAuthenticatedUserID parses/validates the same token a second
    // time on every authenticated call (token-cache lock + dupes).
    ctx.setAttr("auth_user_id", token_info.user_id) catch {};
    return next(ctx);
}

var g_registered_paths: std.StringHashMap(void) = undefined;
var g_registered_paths_init = false;

/// Index registered paths for the auth middleware (404 on unknown paths).
pub fn initRegisteredPaths(allocator: std.mem.Allocator) !void {
    if (g_registered_paths_init) return;
    g_registered_paths = std.StringHashMap(void).init(allocator);
    inline for (h.GatewayRoutes.routes) |r| {
        try g_registered_paths.put(r.path, {});
    }
    try g_registered_paths.put("/openapi.json", {});
    g_registered_paths_init = true;
}

pub fn startHttpServer(io: std.Io, allocator: std.mem.Allocator, port: u16) !void {
    g_server = http.Server.init(io, allocator, port);
    var server = &g_server.?;
    server.withGracefulDrain(zmodu.getInFlightCounter());
    try server.addMiddleware(.{ .func = requestArenaMiddleware });
    try server.addMiddleware(.{ .func = corsMiddleware });
    // Production security headers (HSTS, frame/type protections, referrer policy)
    try server.addMiddleware(try zmodu.http.http_middleware.securityHeaders(null));
    try server.addMiddleware(.{ .func = jwtAuthMiddleware });

    g_app_state = AppState{ .gateway = .{} };
    var router = http.Router(AppState).init(io, allocator, server, &g_app_state.?);
    var scoped = router.scope("");
    try scoped.mountAll(.{.{ .Mod = h.GatewayRoutes, .state = &g_app_state.?.gateway }});
    g_catalog = try router.finish();
    g_slot.set(g_catalog.?);

    // OpenAPI 3.x document generated from the route catalog
    // openApiFromCatalog is fallible in newer zmodu (comptime slot pool);
    // SlotPoolExhausted here would mean max_openapi_bindings needs raising.
    const openapi_handler = http.openApiFromCatalog(&g_slot, .{
        .title = "ZIM Server API",
        .version = "0.4.0",
        .description = "OpenIM-compatible IM server rewritten in Zig on zmodu",
    }) catch return error.SlotPoolExhausted;
    try server.addRoute(.{
        .method = .GET,
        .path = "openapi.json",
        .handler = openapi_handler,
    });

    try initRegisteredPaths(allocator);

    // A process restart ends all rooms from the previous run; archive them
    // before accepting clients so stale rooms cannot be joined.
    @import("rtc/store.zig").archiveStaleMeetings();

    // Media plane is optional: report whether joins can hand out SFU tokens.
    const rtc_sfu = @import("rtc/sfu.zig");
    const rtc_cfg = @import("../config/api.zig").getConfig().rtc;
    core.logJson(.{
        .event = "rtc_media_plane",
        .configured = rtc_sfu.isConfigured(rtc_cfg),
        .sfu_url = rtc_cfg.sfu_url,
        .webhook = rtc_cfg.webhook_secret.len > 0,
        .token_ttl_seconds = rtc_cfg.token_ttl_seconds,
    });

    g_server_thread = try server.runInBackground();
    std.log.info("HTTP server started on http://0.0.0.0:{d} (zmodu http.Server + ComptimeRouter)", .{port});
}

/// Public RTC participant lookup for signal delivery scoping (used by main to
/// wire the websocket callback without a module dependency cycle).
pub fn getRtcParticipantIds(room_id: []const u8) ![]const []const u8 {
    return @import("rtc/store.zig").getParticipantIds(room_id);
}
