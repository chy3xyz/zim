const std = @import("std");
const zmodu = @import("zmodu");
const core = @import("core");
const config_mod = @import("../config/api.zig");
const user_mod = @import("../../modules/user/api.zig");
const admin_mod = @import("../admin/service.zig");
const model = @import("model.zig");
const persistence = @import("persistence.zig");

fn md5Hex(allocator: std.mem.Allocator, input: []const u8) ![]const u8 {
    var md5 = std.crypto.hash.Md5.init(.{});
    md5.update(input);
    var digest: [16]u8 = undefined;
    md5.final(&digest);
    return try std.fmt.allocPrint(allocator, "{s}", .{std.fmt.bytesToHex(digest, .lower)});
}

// ── Login brute-force limiter (per-user, in-memory) ─────────────────
const LoginAttempt = struct {
    count: u32,
    window_start: i64,
};
const MAX_LOGIN_ATTEMPTS = 5;
const LOGIN_WINDOW_MS = 15 * 60 * 1000;

var g_login_attempts: std.StringHashMap(LoginAttempt) = undefined;
var g_login_limiter_init = false;
var g_login_mutex: std.atomic.Mutex = .unlocked;

pub fn initLoginLimiter(allocator: std.mem.Allocator) void {
    if (g_login_limiter_init) return;
    g_login_attempts = std.StringHashMap(LoginAttempt).init(allocator);
    g_login_limiter_init = true;
}

// ── Token verification cache ────────────────────────────────────────
// Every authenticated request used to hit PostgreSQL. A 10s TTL collapses a
// burst of requests on the same token into one lookup and keeps the zent pool
// out of the hot path. `forceLogout` clears the cache immediately, so the
// worst-case revocation delay is the TTL.
const TOKEN_CACHE_TTL_S: i64 = 10;
const TOKEN_CACHE_MAX: usize = 4096;
const TokenCacheEntry = struct {
    user_id: []u8,
    platform_id: i32,
    expire_time: i64,
    cached_at: i64,
};

var g_token_cache: std.StringHashMap(TokenCacheEntry) = undefined;
var g_token_cache_init = false;
var g_token_mutex: std.atomic.Mutex = .unlocked;

pub fn initTokenCache(allocator: std.mem.Allocator) void {
    if (g_token_cache_init) return;
    g_token_cache = std.StringHashMap(TokenCacheEntry).init(allocator);
    g_token_cache_init = true;
}

fn lockTokenCache() void {
    while (!g_token_mutex.tryLock()) std.Thread.yield() catch {};
}

pub fn deinitTokenCache() void {
    if (!g_token_cache_init) return;
    lockTokenCache();
    defer g_token_mutex.unlock();
    var it = g_token_cache.iterator();
    while (it.next()) |entry| {
        core.getGlobalAllocator().free(entry.key_ptr.*);
        core.getGlobalAllocator().free(entry.value_ptr.user_id);
    }
    g_token_cache.deinit();
    g_token_cache_init = false;
}

pub fn invalidateTokenCache() void {
    if (!g_token_cache_init) return;
    lockTokenCache();
    defer g_token_mutex.unlock();
    var it = g_token_cache.iterator();
    while (it.next()) |entry| {
        core.getGlobalAllocator().free(entry.key_ptr.*);
        core.getGlobalAllocator().free(entry.value_ptr.user_id);
    }
    g_token_cache.clearRetainingCapacity();
}

fn tokenCacheGet(token: []const u8) ?model.TokenInfo {
    if (!g_token_cache_init) return null;
    // Returned strings belong to the caller's context: request arena in HTTP,
    // global allocator for WS handshakes. Callers free them with
    // `core.getAllocator()`, so the dupe must come from the same allocator.
    const allocator = core.getAllocator();
    lockTokenCache();
    defer g_token_mutex.unlock();
    const entry = g_token_cache.getPtr(token) orelse return null;
    const now = core.unixNowSeconds();
    if (entry.expire_time <= now or now - entry.cached_at > TOKEN_CACHE_TTL_S) {
        // Cached entry strings were allocated with the global allocator (see
        // tokenCachePut / deinitTokenCache) — never release them through the
        // request allocator, or arenas silently swallow the free.
        core.getGlobalAllocator().free(entry.user_id);
        const key = g_token_cache.fetchRemove(token).?.key;
        core.getGlobalAllocator().free(key);
        return null;
    }
    return .{
        .token = allocator.dupe(u8, token) catch return null,
        .user_id = allocator.dupe(u8, entry.user_id) catch return null,
        .expire_time = entry.expire_time,
        .platform_id = entry.platform_id,
    };
}

fn tokenCachePut(token: []const u8, info: model.TokenInfo) void {
    if (!g_token_cache_init) return;
    const allocator = core.getGlobalAllocator();
    lockTokenCache();
    defer g_token_mutex.unlock();
    if (g_token_cache.count() >= TOKEN_CACHE_MAX) {
        var it = g_token_cache.iterator();
        while (it.next()) |entry| {
            allocator.free(entry.key_ptr.*);
            allocator.free(entry.value_ptr.user_id);
        }
        g_token_cache.clearRetainingCapacity();
    }
    const key = allocator.dupe(u8, token) catch return;
    const user = allocator.dupe(u8, info.user_id) catch {
        allocator.free(key);
        return;
    };
    const gop = g_token_cache.getOrPut(key) catch {
        allocator.free(key);
        allocator.free(user);
        return;
    };
    if (gop.found_existing) {
        allocator.free(key);
        allocator.free(gop.value_ptr.user_id);
    }
    gop.value_ptr.* = .{
        .user_id = user,
        .platform_id = info.platform_id,
        .expire_time = info.expire_time,
        .cached_at = core.unixNowSeconds(),
    };
}

pub fn deinitLoginLimiter() void {
    if (!g_login_limiter_init) return;
    while (!g_login_mutex.tryLock()) {
        std.Thread.yield() catch {};
    }
    defer g_login_mutex.unlock();
    var it = g_login_attempts.iterator();
    while (it.next()) |entry| core.getGlobalAllocator().free(entry.key_ptr.*);
    g_login_attempts.deinit();
    g_login_limiter_init = false;
}

pub fn loginAllowed(user_id: []const u8) bool {
    while (!g_login_mutex.tryLock()) {
        std.Thread.yield() catch {};
    }
    defer g_login_mutex.unlock();
    const now = core.unixNowMillis();
    if (g_login_attempts.get(user_id)) |entry| {
        if (now - entry.window_start > LOGIN_WINDOW_MS) {
            g_login_attempts.getPtr(user_id).?.window_start = now;
            g_login_attempts.getPtr(user_id).?.count = 0;
            return true;
        }
        return entry.count < MAX_LOGIN_ATTEMPTS;
    }
    return true;
}

pub fn recordLoginFailure(user_id: []const u8) void {
    while (!g_login_mutex.tryLock()) {
        std.Thread.yield() catch {};
    }
    defer g_login_mutex.unlock();
    const now = core.unixNowMillis();
    const gop = g_login_attempts.getOrPut(user_id) catch return;
    if (!gop.found_existing) {
        // Take ownership of the key (map outlives the request arena)
        gop.key_ptr.* = core.getGlobalAllocator().dupe(u8, user_id) catch return;
        gop.value_ptr.* = .{ .count = 1, .window_start = now };
        return;
    }
    if (now - gop.value_ptr.window_start > LOGIN_WINDOW_MS) {
        gop.value_ptr.* = .{ .count = 1, .window_start = now };
    } else {
        gop.value_ptr.count += 1;
    }
}

// ── Auth endpoint per-IP rate limiter (Phase 122, roadmap M-4) ──────
// Fixed-window counter keyed by client IP across credential endpoints
// (/account/register, /account/code/send, /account/code/verify,
// /account/password/reset). Unknown IPs (Testkit / no peer info) are never
// limited, matching the IP-ban semantics.
const IpAttempt = struct {
    count: u32,
    window_start: i64,
};
const IP_LIMITER_MAX_ENTRIES: usize = 65_536;

var g_ip_attempts: std.StringHashMap(IpAttempt) = undefined;
var g_ip_limiter_init = false;
var g_ip_mutex: std.atomic.Mutex = .unlocked;

pub fn initIpRateLimiter(allocator: std.mem.Allocator) void {
    if (g_ip_limiter_init) return;
    g_ip_attempts = std.StringHashMap(IpAttempt).init(allocator);
    g_ip_limiter_init = true;
}

pub fn deinitIpRateLimiter() void {
    if (!g_ip_limiter_init) return;
    while (!g_ip_mutex.tryLock()) std.Thread.yield() catch {};
    defer g_ip_mutex.unlock();
    var it = g_ip_attempts.iterator();
    while (it.next()) |entry| core.getGlobalAllocator().free(entry.key_ptr.*);
    g_ip_attempts.deinit();
    g_ip_limiter_init = false;
}

/// True when this attempt fits within `limit` requests per `window_ms` for
/// `ip`; counts the attempt. `limit == 0`, empty or `"unknown"` IPs are
/// unlimited. The table is bounded: once it reaches the cap it is cleared
/// (an IP-spoofing flood must not grow memory without bound).
pub fn allowIpAuthAttempt(ip: []const u8, limit: u32, window_ms: i64) bool {
    if (!g_ip_limiter_init or limit == 0 or ip.len == 0 or std.mem.eql(u8, ip, "unknown")) return true;
    while (!g_ip_mutex.tryLock()) std.Thread.yield() catch {};
    defer g_ip_mutex.unlock();
    const now = core.unixNowMillis();
    if (g_ip_attempts.count() >= IP_LIMITER_MAX_ENTRIES) {
        var it = g_ip_attempts.iterator();
        while (it.next()) |entry| core.getGlobalAllocator().free(entry.key_ptr.*);
        g_ip_attempts.clearRetainingCapacity();
    }
    const gop = g_ip_attempts.getOrPut(ip) catch return true;
    if (!gop.found_existing) {
        const key = core.getGlobalAllocator().dupe(u8, ip) catch {
            _ = g_ip_attempts.remove(ip);
            return true;
        };
        gop.key_ptr.* = key;
        gop.value_ptr.* = .{ .count = 1, .window_start = now };
        return true;
    }
    if (window_ms <= 0 or now - gop.value_ptr.window_start >= window_ms) {
        gop.value_ptr.* = .{ .count = 1, .window_start = now };
        return true;
    }
    if (gop.value_ptr.count >= limit) return false;
    gop.value_ptr.count += 1;
    return true;
}

pub const AuthService = struct {
    allocator: std.mem.Allocator,
    secret: []const u8,
    expiry_hours: u32,
    pers: persistence.AuthPersistence,

    pub fn init(allocator: std.mem.Allocator, secret: []const u8, expiry_hours: u32, db: anytype) !AuthService {
        // Config hot-reload frees the old config strings. Keep an owned copy so
        // token validation never reads reclaimed memory.
        const owned_secret = try core.getGlobalAllocator().dupe(u8, secret);
        return .{
            .allocator = allocator,
            .secret = owned_secret,
            .expiry_hours = expiry_hours,
            .pers = persistence.AuthPersistence.init(allocator, db),
        };
    }

    pub fn deinit(self: *AuthService) void {
        if (self.secret.len > 0) core.getGlobalAllocator().free(self.secret);
        self.secret = &.{};
    }

    pub fn register(self: *AuthService, input: model.RegisterInput) !model.TokenInfo {
        const user = try user_mod.createUser(user_mod.UserCreateInput{
            .user_id = input.user_id,
            .nickname = input.nickname,
            .face_url = input.face_url,
            .gender = input.gender,
            .area_code = input.area_code,
            .telephone = input.telephone,
        });

        const token = try self.generateToken(user.user_id, 1);
        // A token that was never persisted fails every subsequent request;
        // surface the storage error instead of returning a dead token.
        try self.pers.storeToken(user.user_id, token.token, 1, self.expiry_hours);

        return token;
    }

    pub fn login(self: *AuthService, input: model.LoginInput) !model.TokenInfo {
        // A database failure is not "no such user": swallowing it here turned a
        // transient outage into `UserNotFound` (clients read that as a deleted
        // account). Propagate so the gateway answers a driver/storage error.
        const user = try user_mod.getUser(input.user_id);
        if (user == null) return error.UserNotFound;

        const token = try self.generateToken(input.user_id, input.platform_id);
        try self.pers.storeToken(input.user_id, token.token, input.platform_id, self.expiry_hours);
        user_mod.setOnline(input.user_id, true);

        return token;
    }

    pub fn parseToken(self: *AuthService, token: []const u8) !model.TokenInfo {
        if (tokenCacheGet(token)) |info| return info;
        const info = try self.pers.parseToken(token);
        tokenCachePut(token, info);
        return info;
    }

    pub fn forceLogout(self: *AuthService, user_id: []const u8) void {
        self.pers.deleteByUser(user_id);
        invalidateTokenCache();
        user_mod.setOnline(user_id, false);
    }

    pub fn registerWithPassword(self: *AuthService, nickname: []const u8, password: []const u8, area_code: ?[]const u8, phone_number: ?[]const u8, email: ?[]const u8, account: ?[]const u8) !model.TokenInfo {
        var user_id: []const u8 = "";
        if (account) |a| {
            user_id = a;
        } else if (phone_number) |p| {
            user_id = p;
        } else if (email) |e| {
            user_id = e;
        } else {
            // Generate random user_id
            var bytes: [16]u8 = undefined;
            core.secureRandomBytes(&bytes);
            user_id = try std.fmt.allocPrint(self.allocator, "user_{x}", .{std.mem.readInt(u128, &bytes, .big)});
        }

        // Pass the raw password; UserService.create hashes it once with
        // zmodu.security.PasswordEncoder (PBKDF2-HMAC-SHA256). Hashing here
        // too would double-hash and break login verification.
        const user = try user_mod.createUser(user_mod.UserCreateInput{
            .user_id = user_id,
            .nickname = nickname,
            .password = password,
            .area_code = area_code orelse "",
            .telephone = phone_number orelse "",
        });

        const token = try self.generateToken(user.user_id, 1);
        try self.pers.storeToken(user.user_id, token.token, 1, self.expiry_hours);
        return token;
    }

    pub fn loginWithPassword(self: *AuthService, user_id: []const u8, password: []const u8, platform_id: i32) !model.TokenInfo {
        if (!loginAllowed(user_id)) return error.TooManyAttempts;
        // Admin block (Phase 89): banned accounts cannot log in.
        if (admin_mod.isBlocked(user_id)) return error.BannedUser;
        // See `login`: a storage error must not masquerade as a missing user.
        const user = try user_mod.getUser(user_id);
        if (user == null) return error.UserNotFound;

        const input_hash = try md5Hex(self.allocator, password);
        defer self.allocator.free(input_hash);

        // Support both MD5 hashes (Flutter) and PBKDF2 hashes (web/admin)
        const hash_matches = if (user.?.password_hash.len == 32)
            core.secretEquals(input_hash, user.?.password_hash)
        else
            user_mod.verifyPassword(user_id, password);

        if (!hash_matches) {
            recordLoginFailure(user_id);
            return error.InvalidPassword;
        }

        const token = try self.generateToken(user_id, platform_id);
        try self.pers.storeToken(user_id, token.token, platform_id, self.expiry_hours);
        user_mod.setOnline(user_id, true);
        return token;
    }

    pub fn changePassword(self: *AuthService, user_id: []const u8, current_password: []const u8, new_password: []const u8) !bool {
        const user = try user_mod.getUser(user_id);
        if (user == null) return error.UserNotFound;

        const input_hash = try md5Hex(self.allocator, current_password);
        defer self.allocator.free(input_hash);

        const hash_matches = if (user.?.password_hash.len == 32)
            core.secretEquals(input_hash, user.?.password_hash)
        else
            user_mod.verifyPassword(user_id, current_password);

        if (!hash_matches) return error.InvalidPassword;

        // Never downgrade to MD5. Login still accepts legacy 32-char MD5 hashes,
        // but every password change upgrades the stored hash to PBKDF2.
        var encoder = zmodu.security.PasswordEncoder.init(self.allocator, core.getIo());
        const new_hash = try encoder.encode(new_password);
        defer self.allocator.free(new_hash);

        return user_mod.updatePassword(user_id, new_hash);
    }

    pub fn getAdminToken(self: *AuthService, secret: []const u8, user_id: []const u8) !model.TokenInfo {
        // `/auth/get_admin_token` proves knowledge of the admin credential, not
        // the JWT signer. `[admin] secret` wins when configured; the legacy
        // fallback is `[jwt] secret` (same value the admin panel already holds).
        const admin_secret = config_mod.effectiveAdminSecret(config_mod.getConfig());
        if (config_mod.isWeakJwtSecret(admin_secret)) return error.InvalidSecret;
        if (!core.secretEquals(secret, admin_secret)) return error.InvalidSecret;
        // A storage error is not "not an admin": propagate it (see `login`).
        const user = try user_mod.getUser(user_id);
        if (user == null or user.?.app_manager_level != user_mod.APP_MANAGER_ADMIN) return error.AdminUserRequired;
        const info = try self.generateToken(user_id, 1);
        // Persist — parseToken validates against auth_tokens, so an
        // unpersisted token is unusable (pre-existing bug: every admin-token
        // request 401'd because the token was never stored).
        self.pers.storeToken(user_id, info.token, 1, self.expiry_hours) catch |err| {
            std.log.err("storeToken failed for admin token: {}", .{err});
            return error.InternalError;
        };
        return info;
    }

    pub fn sendVerificationCode(self: *AuthService, phone_number: ?[]const u8, email: ?[]const u8, area_code: ?[]const u8) ![]const u8 {
        const code = try self.pers.createVerificationCode(phone_number, email, area_code);
        return code;
    }

    pub fn deliverVerificationCode(self: *AuthService, code: []const u8, phone_number: ?[]const u8, email: ?[]const u8, area_code: ?[]const u8) !void {
        const cfg = config_mod.getConfig().auth;
        if (cfg.code_delivery_url.len == 0) return error.CodeDeliveryNotConfigured;

        const payload = try std.json.Stringify.valueAlloc(self.allocator, .{
            .phoneNumber = phone_number orelse "",
            .email = email orelse "",
            .areaCode = area_code orelse "",
            .code = code,
        }, .{});
        defer self.allocator.free(payload);

        var client = zmodu.http.HttpClient.init(self.allocator, core.getIo(), 1, cfg.code_delivery_timeout_ms);
        defer client.deinit();
        var req = zmodu.http.HttpClient.HttpRequest.init(self.allocator, "POST", cfg.code_delivery_url);
        defer req.deinit();
        try req.setHeader("Content-Type", "application/json");
        if (cfg.code_delivery_secret.len > 0) try req.setHeader("X-Code-Secret", cfg.code_delivery_secret);
        try req.setBody(payload);
        var resp = try client.request(req);
        defer resp.deinit();
        if (!resp.isSuccess()) return error.CodeDeliveryFailed;
    }

    pub fn verifyCode(self: *AuthService, phone_number: ?[]const u8, email: ?[]const u8, area_code: ?[]const u8, code: []const u8) bool {
        return self.pers.checkVerificationCode(phone_number, email, area_code, code);
    }

    pub fn resetPassword(self: *AuthService, user_id: []const u8, new_password: []const u8) !bool {
        var encoder = zmodu.security.PasswordEncoder.init(self.allocator, core.getIo());
        const new_hash = try encoder.encode(new_password);
        defer self.allocator.free(new_hash);
        return user_mod.updatePassword(user_id, new_hash);
    }

    pub fn generateToken(self: *AuthService, user_id: []const u8, platform_id: i32) !model.TokenInfo {
        const now = core.unixNowSeconds();
        const exp = now + (@as(i64, self.expiry_hours) * 3600);

        var random_bytes: [32]u8 = undefined;
        // OS CSPRNG instead of a timestamp-seeded PRNG
        core.secureRandomBytes(&random_bytes);

        const token_hex = try std.fmt.allocPrint(self.allocator, "{x}", .{std.mem.readInt(u256, &random_bytes, .big)});
        const token = try std.fmt.allocPrint(self.allocator, "zim_{s}_{s}", .{ user_id, token_hex });

        return model.TokenInfo{
            .token = token,
            .user_id = try self.allocator.dupe(u8, user_id),
            .expire_time = exp,
            .platform_id = platform_id,
        };
    }
};
