//! Real vendor push delivery: Firebase Cloud Messaging (HTTP v1) and Apple
//! Push Notification service (token auth / ES256).
//!
//! Both vendors are reached through `curl` because APNs requires HTTP/2 and
//! Zig's std HTTP client is HTTP/1.1. FCM needs an RS256-signed OAuth2
//! assertion; Zig std has no RSA signer, so the assertion is signed with the
//! `openssl` CLI (the private key is written to a 0600 temporary file and
//! removed immediately). APNs ES256 uses `std.crypto.sign.ecdsa` directly.
//!
//! Delivery is best-effort per device token: one bad token must not fail the
//! whole push. Permanent token failures (FCM UNREGISTERED / APNs
//! BadDeviceToken|Unregistered) are reported back so the caller can delete the
//! row from `fcm_tokens`.
//!
//! Tests in this file never touch the network or the filesystem: payload
//! builders, JWT shapes, platform routing, config validation and token-cache
//! expiry are pure functions.

const std = @import("std");
const builtin = @import("builtin");
const core = @import("core");
const config_mod = @import("../../config/api.zig");

const EcdsaP256Sha256 = std.crypto.sign.ecdsa.EcdsaP256Sha256;

pub const PushConfig = config_mod.PushConfig;

// ── OpenIM platform ids ─────────────────────────────────────────
// Mirrors `pkg/common/constant.PlatformID` in the Go server. APNs covers
// Apple platforms (iOS/iPadOS/macOS); Android phones and tablets use FCM.
// Web/mini-web/windows/linux clients have no vendor push channel here.
pub const PlatformId = struct {
    pub const ios: i32 = 1;
    pub const android: i32 = 2;
    pub const windows: i32 = 3;
    pub const macos: i32 = 4;
    pub const web: i32 = 5;
    pub const mini_web: i32 = 6;
    pub const linux: i32 = 7;
    pub const android_pad: i32 = 8;
    pub const ipad: i32 = 9;
};

pub const Vendor = enum { fcm, apns };

pub fn vendorForPlatform(platform_id: i32) ?Vendor {
    return switch (platform_id) {
        PlatformId.ios, PlatformId.macos, PlatformId.ipad => .apns,
        PlatformId.android, PlatformId.android_pad => .fcm,
        else => null,
    };
}

/// One notification to deliver. `payload_json` is the raw message event
/// envelope (already valid JSON); it is embedded as a string in FCM data and
/// as a custom key for APNs so clients can deep-link without a second fetch.
pub const Notification = struct {
    title: []const u8,
    body: []const u8,
    sound: []const u8 = "default",
    badge: i32 = 1,
    conversation_id: []const u8 = "",
    server_msg_id: []const u8 = "",
    sender_id: []const u8 = "",
    payload_json: []const u8 = "",
};

// ── Config validation ───────────────────────────────────────────

pub const ConfigError = error{
    FcmConfigIncomplete,
    ApnsConfigIncomplete,
    InvalidVendorTimeout,
};

pub fn fcmConfigured(cfg: PushConfig) bool {
    return cfg.fcm_service_account_json.len > 0;
}

pub fn apnsConfigured(cfg: PushConfig) bool {
    return cfg.apns_key_path.len > 0;
}

/// True when at least one vendor can accept pushes. The external gateway
/// (`offline_url`) is a separate path and is not considered here.
pub fn isVendorEnabled(cfg: PushConfig) bool {
    return fcmConfigured(cfg) or apnsConfigured(cfg);
}

/// Startup validation. A partially configured vendor is an error rather than a
/// silent no-op: otherwise every message is queued forever with no delivery.
pub fn validateConfig(allocator: std.mem.Allocator, cfg: PushConfig) ConfigError!void {
    if (cfg.vendor_timeout_ms == 0) return error.InvalidVendorTimeout;

    if (fcmConfigured(cfg)) {
        if (cfg.fcm_project_id.len == 0) return error.FcmConfigIncomplete;
        const source = std.mem.trim(u8, cfg.fcm_service_account_json, " \t\r\n");
        if (source.len == 0) return error.FcmConfigIncomplete;
        if (source[0] == '{') {
            const Account = struct {
                client_email: []const u8 = "",
                private_key: []const u8 = "",
            };
            const parsed = std.json.parseFromSlice(Account, allocator, source, .{ .ignore_unknown_fields = true }) catch
                return error.FcmConfigIncomplete;
            defer parsed.deinit();
            if (parsed.value.client_email.len == 0 or parsed.value.private_key.len == 0)
                return error.FcmConfigIncomplete;
        }
    }

    const apns_fields = [_][]const u8{
        cfg.apns_key_path,
        cfg.apns_key_id,
        cfg.apns_team_id,
        cfg.apns_topic,
    };
    var any_apns = false;
    for (apns_fields) |field| {
        if (field.len > 0) any_apns = true;
    }
    if (any_apns) {
        for (apns_fields) |field| {
            if (field.len == 0) return error.ApnsConfigIncomplete;
        }
    }
}

// ── Payload builders (pure) ─────────────────────────────────────

/// Vendors cap payloads at ~4 KiB (APNs rejects larger frames; FCM rejects
/// oversized messages). Message content can be up to 64 KiB, so the raw event
/// envelope is only embedded when it comfortably fits and the visible text is
/// clipped. Clients fetch the full message by seq/conversation id.
pub const max_vendor_payload_json = 1024;
pub const max_vendor_title = 100;
pub const max_vendor_body = 300;

/// Clip `s` to `max` bytes without splitting a UTF-8 sequence.
pub fn clipUtf8(s: []const u8, max: usize) []const u8 {
    if (s.len <= max) return s;
    var end = max;
    while (end > 0 and (s[end] & 0xC0) == 0x80) end -= 1;
    return s[0..end];
}

fn vendorPayloadJson(n: Notification) []const u8 {
    return if (n.payload_json.len <= max_vendor_payload_json) n.payload_json else "";
}

/// FCM HTTP v1 `messages:send` body.
pub fn buildFcmPayload(allocator: std.mem.Allocator, token: []const u8, n: Notification) ![]u8 {
    const Data = struct {
        conversationID: []const u8,
        serverMsgID: []const u8,
        senderID: []const u8,
        payload: []const u8,
    };
    const AndroidNotification = struct {
        sound: []const u8,
        channel_id: []const u8,
        notification_count: i32,
    };
    const AndroidConfig = struct {
        priority: []const u8,
        notification: AndroidNotification,
    };
    const NotificationBody = struct {
        title: []const u8,
        body: []const u8,
    };
    const Message = struct {
        token: []const u8,
        notification: NotificationBody,
        data: Data,
        android: AndroidConfig,
    };
    const Body = struct { message: Message };

    return std.json.Stringify.valueAlloc(allocator, Body{
        .message = .{
            .token = token,
            .notification = .{
                .title = clipUtf8(n.title, max_vendor_title),
                .body = clipUtf8(n.body, max_vendor_body),
            },
            .data = .{
                .conversationID = n.conversation_id,
                .serverMsgID = n.server_msg_id,
                .senderID = n.sender_id,
                .payload = vendorPayloadJson(n),
            },
            .android = .{
                .priority = "high",
                .notification = .{
                    .sound = n.sound,
                    .channel_id = "zim_messages",
                    .notification_count = n.badge,
                },
            },
        },
    }, .{});
}

/// APNs payload (`aps` + OpenIM identifiers as custom keys).
pub fn buildApnsPayload(allocator: std.mem.Allocator, n: Notification) ![]u8 {
    const Alert = struct {
        title: []const u8,
        body: []const u8,
    };
    const Aps = struct {
        alert: Alert,
        sound: []const u8,
        badge: i32,
        @"mutable-content": u8,
    };
    const Body = struct {
        aps: Aps,
        conversationID: []const u8,
        serverMsgID: []const u8,
        senderID: []const u8,
        payload: []const u8,
    };

    return std.json.Stringify.valueAlloc(allocator, Body{
        .aps = .{
            .alert = .{
                .title = clipUtf8(n.title, max_vendor_title),
                .body = clipUtf8(n.body, max_vendor_body),
            },
            .sound = n.sound,
            .badge = n.badge,
            .@"mutable-content" = 1,
        },
        .conversationID = n.conversation_id,
        .serverMsgID = n.server_msg_id,
        .senderID = n.sender_id,
        .payload = vendorPayloadJson(n),
    }, .{});
}

// ── JWT helpers ─────────────────────────────────────────────────

pub fn base64UrlEncode(allocator: std.mem.Allocator, input: []const u8) ![]u8 {
    const encoder = std.base64.url_safe_no_pad.Encoder;
    const out = try allocator.alloc(u8, encoder.calcSize(input.len));
    _ = encoder.encode(out, input);
    return out;
}

pub fn base64UrlDecode(allocator: std.mem.Allocator, input: []const u8) ![]u8 {
    const decoder = std.base64.url_safe_no_pad.Decoder;
    const size = try decoder.calcSizeForSlice(input);
    const out = try allocator.alloc(u8, size);
    errdefer allocator.free(out);
    try decoder.decode(out, input);
    return out;
}

pub const fcm_jwt_header = "{\"alg\":\"RS256\",\"typ\":\"JWT\"}";

pub fn fcmJwtClaimsAlloc(allocator: std.mem.Allocator, client_email: []const u8, now: i64) ![]u8 {
    const Claims = struct {
        iss: []const u8,
        scope: []const u8,
        aud: []const u8,
        iat: i64,
        exp: i64,
    };
    return std.json.Stringify.valueAlloc(allocator, Claims{
        .iss = client_email,
        .scope = "https://www.googleapis.com/auth/firebase.messaging",
        .aud = "https://oauth2.googleapis.com/token",
        .iat = now,
        .exp = now + 3600,
    }, .{});
}

pub fn apnsJwtHeaderAlloc(allocator: std.mem.Allocator, key_id: []const u8) ![]u8 {
    const Header = struct {
        alg: []const u8,
        kid: []const u8,
    };
    return std.json.Stringify.valueAlloc(allocator, Header{ .alg = "ES256", .kid = key_id }, .{});
}

pub fn apnsJwtClaimsAlloc(allocator: std.mem.Allocator, team_id: []const u8, now: i64) ![]u8 {
    const Claims = struct {
        iss: []const u8,
        iat: i64,
    };
    return std.json.Stringify.valueAlloc(allocator, Claims{ .iss = team_id, .iat = now }, .{});
}

pub fn signingInputAlloc(allocator: std.mem.Allocator, header_json: []const u8, claims_json: []const u8) ![]u8 {
    const header_b64 = try base64UrlEncode(allocator, header_json);
    defer allocator.free(header_b64);
    const claims_b64 = try base64UrlEncode(allocator, claims_json);
    defer allocator.free(claims_b64);
    return std.fmt.allocPrint(allocator, "{s}.{s}", .{ header_b64, claims_b64 });
}

/// Build an APNs provider JWT from the raw 32-byte P-256 private scalar.
pub fn apnsJwtFromKeyAlloc(
    allocator: std.mem.Allocator,
    secret_bytes: [32]u8,
    key_id: []const u8,
    team_id: []const u8,
    now: i64,
) ![]u8 {
    const header_json = try apnsJwtHeaderAlloc(allocator, key_id);
    defer allocator.free(header_json);
    const claims_json = try apnsJwtClaimsAlloc(allocator, team_id, now);
    defer allocator.free(claims_json);

    const signing_input = try signingInputAlloc(allocator, header_json, claims_json);
    defer allocator.free(signing_input);

    const secret_key = try EcdsaP256Sha256.SecretKey.fromBytes(secret_bytes);
    const key_pair = try EcdsaP256Sha256.KeyPair.fromSecretKey(secret_key);
    var noise: [EcdsaP256Sha256.noise_length]u8 = undefined;
    core.secureRandomBytes(&noise);
    const signature = try key_pair.sign(signing_input, noise);

    const sig_b64 = try base64UrlEncode(allocator, &signature.toBytes());
    defer allocator.free(sig_b64);
    return std.fmt.allocPrint(allocator, "{s}.{s}", .{ signing_input, sig_b64 });
}

/// Extract the raw P-256 scalar from an APNs `.p8` (PKCS#8/PEM) key. Also
/// accepts a raw 32-byte scalar or base64 of one (handy for secret managers).
pub fn parseApnsKey(allocator: std.mem.Allocator, content: []const u8) ![32]u8 {
    const trimmed = std.mem.trim(u8, content, " \t\r\n");
    if (trimmed.len == 32) return trimmed[0..32].*;

    var der_buf: ?[]u8 = null;
    defer if (der_buf) |b| allocator.free(b);

    var der: []const u8 = trimmed;
    if (std.mem.startsWith(u8, trimmed, "-----BEGIN")) {
        // Keep only the base64 body between the PEM guards; the guard words
        // themselves are alphanumeric and must not be decoded.
        const header_end = std.mem.indexOfScalar(u8, trimmed, '\n') orelse return error.InvalidApnsKey;
        const end_idx = std.mem.indexOf(u8, trimmed, "-----END") orelse return error.InvalidApnsKey;
        if (end_idx <= header_end) return error.InvalidApnsKey;
        var b64 = std.ArrayList(u8).empty;
        defer b64.deinit(allocator);
        for (trimmed[header_end + 1 .. end_idx]) |c| {
            if (c == '\r' or c == '\n' or c == ' ' or c == '\t') continue;
            if (!(std.ascii.isAlphanumeric(c) or c == '+' or c == '/' or c == '='))
                return error.InvalidApnsKey;
            try b64.append(allocator, c);
        }
        const decoder = std.base64.standard.Decoder;
        const size = try decoder.calcSizeForSlice(b64.items);
        const decoded = try allocator.alloc(u8, size);
        errdefer allocator.free(decoded);
        try decoder.decode(decoded, b64.items);
        der_buf = decoded;
        der = decoded;
    } else if (trimmed[0] != 0x30) {
        // Not DER: try base64 (padded or not).
        const decoder = std.base64.standard.Decoder;
        const size = decoder.calcSizeForSlice(trimmed) catch return error.InvalidApnsKey;
        const decoded = try allocator.alloc(u8, size);
        errdefer allocator.free(decoded);
        decoder.decode(decoded, trimmed) catch return error.InvalidApnsKey;
        if (decoded.len == 32) {
            const out = decoded[0..32].*;
            allocator.free(decoded);
            return out;
        }
        der_buf = decoded;
        der = decoded;
    }

    // ECPrivateKey: SEQUENCE { INTEGER 1, OCTET STRING (32) key, ... }.
    // PKCS#8 wraps it, but the private scalar is still a 32-byte OCTET STRING.
    var i: usize = 0;
    while (i + 34 <= der.len) : (i += 1) {
        if (der[i] == 0x04 and der[i + 1] == 0x20) {
            return der[i + 2 ..][0..32].*;
        }
    }
    return error.InvalidApnsKey;
}

// ── Token cache ─────────────────────────────────────────────────

/// Caches OAuth/provider tokens until shortly before they expire. The 60s
/// safety margin (capped at half the lifetime) avoids sending a token that
/// expires while the HTTP request is in flight.
pub const TokenCache = struct {
    allocator: std.mem.Allocator,
    mutex: std.atomic.Mutex = .unlocked,
    token: ?[]u8 = null,
    expires_at: i64 = 0,

    pub fn init(allocator: std.mem.Allocator) TokenCache {
        return .{ .allocator = allocator };
    }

    fn lock(self: *TokenCache) void {
        while (!self.mutex.tryLock()) std.atomic.spinLoopHint();
    }

    fn unlock(self: *TokenCache) void {
        self.mutex.unlock();
    }

    pub fn deinit(self: *TokenCache) void {
        self.lock();
        defer self.unlock();
        if (self.token) |t| self.allocator.free(t);
        self.token = null;
        self.expires_at = 0;
    }

    pub fn lifetime(expires_in: i64) i64 {
        // A token that expires within the safety window is not reusable.
        if (expires_in <= 60) return 0;
        const safety = @min(@as(i64, 60), @divTrunc(expires_in, 2));
        return expires_in - safety;
    }

    /// Fresh when a token exists and `now` is strictly before the expiry.
    pub fn isFresh(self: *TokenCache, now: i64) bool {
        self.lock();
        defer self.unlock();
        return self.token != null and now < self.expires_at;
    }

    /// Take ownership of `token` and cache it. Replaces any previous token.
    pub fn store(self: *TokenCache, token: []u8, expires_in: i64, now: i64) !void {
        self.lock();
        defer self.unlock();
        if (self.token) |old| self.allocator.free(old);
        self.token = token;
        self.expires_at = now + lifetime(expires_in);
        if (self.expires_at <= now) {
            // A token we cannot safely reuse is not worth caching.
            self.allocator.free(self.token.?);
            self.token = null;
            self.expires_at = 0;
            return error.TokenExpiredImmediately;
        }
    }

    /// Caller owns the returned duplicate.
    pub fn get(self: *TokenCache, allocator: std.mem.Allocator, now: i64) ?[]u8 {
        self.lock();
        defer self.unlock();
        if (self.token == null or now >= self.expires_at) return null;
        return allocator.dupe(u8, self.token.?) catch null;
    }

    pub fn invalidate(self: *TokenCache) void {
        self.lock();
        defer self.unlock();
        if (self.token) |t| self.allocator.free(t);
        self.token = null;
        self.expires_at = 0;
    }
};

// ── HTTP helper (curl) ──────────────────────────────────────────

const CurlResponse = struct {
    status: u16,
    body: []u8,

    pub fn deinit(self: *CurlResponse, allocator: std.mem.Allocator) void {
        allocator.free(self.body);
    }
};

fn timeoutSeconds(ms: u32) []const u8 {
    // Static strings avoid allocating in the hot path; 1..30s covers the
    // configured range and the default.
    return switch (ms) {
        0...999 => "1",
        1000...1999 => "2",
        2000...2999 => "3",
        3000...3999 => "4",
        4000...4999 => "5",
        5000...5999 => "6",
        6000...7999 => "8",
        8000...9999 => "10",
        10000...14999 => "15",
        15000...19999 => "20",
        20000...29999 => "30",
        else => "60",
    };
}

fn tempPath(allocator: std.mem.Allocator) ![]u8 {
    if (comptime builtin.os.tag == .windows) return error.UnsupportedPlatform;
    var seed: [8]u8 = undefined;
    core.secureRandomBytes(&seed);
    const rnd = std.mem.readInt(u64, &seed, .little);
    return std.fmt.allocPrint(allocator, "/tmp/zim-push-{x}-{x}.tmp", .{ core.unixNowMillis(), rnd });
}

fn writePrivateTempFile(io: std.Io, allocator: std.mem.Allocator, data: []const u8) ![]u8 {
    const path = try tempPath(allocator);
    errdefer allocator.free(path);
    var create_opts: std.Io.Dir.CreateFileOptions = .{ .exclusive = true };
    @field(create_opts, "permissions") = .fromMode(0o600);
    const file = std.Io.Dir.createFileAbsolute(io, path, create_opts) catch |err| switch (err) {
        error.PathAlreadyExists => {
            // Astronomically unlikely; caller treats it as transient.
            return error.TempFileCollision;
        },
        else => return err,
    };
    errdefer std.Io.Dir.deleteFileAbsolute(io, path) catch {};
    defer file.close(io);
    try file.writeStreamingAll(io, data);
    return path;
}

fn deleteTempFile(io: std.Io, path: []const u8) void {
    // Best-effort cleanup of a 0600 temp file; a failure (already deleted /
    // filesystem teardown) is not actionable here.
    std.Io.Dir.deleteFileAbsolute(io, path) catch {}; // audit: ignore b10 — best-effort temp cleanup
}

/// Build a curl `--config` file from request headers. Secrets (FCM/APNs
/// bearer tokens, provider JWTs) must not appear in argv: `/proc/<pid>/cmdline`
/// and `ps` expose command lines to co-tenants and support shells. The file is
/// 0600 and deleted by the caller after curl exits.
fn writeCurlHeaderConfig(
    io: std.Io,
    allocator: std.mem.Allocator,
    headers: []const []const u8,
) ![]u8 {
    return core.writeCurlHeaderConfig(io, allocator, headers);
}

/// POST a body file through curl and return the HTTP status + response body.
/// Request headers go through a private `--config` file, never argv.
fn curlPostFile(
    allocator: std.mem.Allocator,
    io: std.Io,
    url: []const u8,
    headers: []const []const u8,
    body_path: []const u8,
    cfg: PushConfig,
    http2: bool,
) !CurlResponse {
    var argv = std.ArrayList([]const u8).empty;
    defer argv.deinit(allocator);
    const data_arg = try std.fmt.allocPrint(allocator, "@{s}", .{body_path});
    defer allocator.free(data_arg);

    const header_cfg_path = try writeCurlHeaderConfig(io, allocator, headers);
    defer {
        deleteTempFile(io, header_cfg_path);
        allocator.free(header_cfg_path);
    }

    try argv.appendSlice(allocator, &.{
        "curl",       "-sS",                                 "--connect-timeout", "3",
        "--max-time", timeoutSeconds(cfg.vendor_timeout_ms), "-w",                "\n%{http_code}",
        "-X",         "POST",                                "--data-binary",     data_arg,
        "--config",   header_cfg_path,
    });
    if (http2) {
        // APNs only accepts HTTP/2. (On HTTPS curl still negotiates ALPN.)
        try argv.append(allocator, "--http2");
    }
    try argv.append(allocator, url);

    const result = std.process.run(allocator, io, .{
        .argv = argv.items,
        .stdout_limit = .limited(64 * 1024),
        .stderr_limit = .limited(4 * 1024),
    }) catch return error.CurlFailed;
    defer {
        allocator.free(result.stdout);
        allocator.free(result.stderr);
    }

    switch (result.term) {
        .exited => |code| if (code != 0) {
            core.logJson(.{
                .event = "push_vendor_curl_failed",
                .exit = code,
                .err = std.mem.trim(u8, result.stderr, " \t\r\n"),
                .level = "warn",
            });
            return error.CurlFailed;
        },
        else => return error.CurlFailed,
    }

    const split = std.mem.lastIndexOfScalar(u8, result.stdout, '\n') orelse return error.MalformedCurlResponse;
    const status = std.fmt.parseInt(u16, std.mem.trim(u8, result.stdout[split + 1 ..], " \t\r\n"), 10) catch
        return error.MalformedCurlResponse;
    const body = try allocator.dupe(u8, std.mem.trimEnd(u8, result.stdout[0..split], " \t\r\n"));
    return .{ .status = status, .body = body };
}

// ── FCM ─────────────────────────────────────────────────────────

const ServiceAccount = struct {
    client_email: []const u8 = "",
    private_key: []const u8 = "",
    project_id: []const u8 = "",
    token_uri: []const u8 = "https://oauth2.googleapis.com/token",
};

const LoadedAccount = struct {
    client_email: []u8,
    private_key: []u8,
    project_id: []u8,
    token_uri: []u8,

    pub fn deinit(self: *LoadedAccount, allocator: std.mem.Allocator) void {
        allocator.free(self.client_email);
        allocator.free(self.private_key);
        allocator.free(self.project_id);
        allocator.free(self.token_uri);
    }
};

fn loadServiceAccount(
    allocator: std.mem.Allocator,
    io: std.Io,
    cfg: PushConfig,
) !LoadedAccount {
    const source = std.mem.trim(u8, cfg.fcm_service_account_json, " \t\r\n");
    if (source.len == 0) return error.FcmConfigIncomplete;
    var owned_text: ?[]u8 = null;
    defer if (owned_text) |t| allocator.free(t);

    const text = if (source[0] == '{') source else blk: {
        owned_text = std.Io.Dir.cwd().readFileAlloc(io, source, allocator, .limited(1024 * 1024)) catch
            return error.FcmCredentialsUnreadable;
        break :blk owned_text.?;
    };
    const parsed = std.json.parseFromSlice(ServiceAccount, allocator, text, .{ .ignore_unknown_fields = true }) catch
        return error.InvalidFcmCredentials;
    defer parsed.deinit();
    if (parsed.value.client_email.len == 0 or parsed.value.private_key.len == 0)
        return error.InvalidFcmCredentials;
    const project = if (cfg.fcm_project_id.len > 0) cfg.fcm_project_id else parsed.value.project_id;
    if (project.len == 0) return error.FcmConfigIncomplete;

    const client_email = try allocator.dupe(u8, parsed.value.client_email);
    errdefer allocator.free(client_email);
    const private_key = try allocator.dupe(u8, parsed.value.private_key);
    errdefer allocator.free(private_key);
    const project_id = try allocator.dupe(u8, project);
    errdefer allocator.free(project_id);
    const token_uri = try allocator.dupe(u8, parsed.value.token_uri);
    return .{
        .client_email = client_email,
        .private_key = private_key,
        .project_id = project_id,
        .token_uri = token_uri,
    };
}

/// Sign the FCM assertion with the OpenSSL CLI (no RSA implementation in std).
fn signRs256(
    allocator: std.mem.Allocator,
    io: std.Io,
    private_key_pem: []const u8,
    signing_input: []const u8,
) ![]u8 {
    const key_path = try writePrivateTempFile(io, allocator, private_key_pem);
    defer {
        deleteTempFile(io, key_path);
        allocator.free(key_path);
    }
    const input_path = try writePrivateTempFile(io, allocator, signing_input);
    defer {
        deleteTempFile(io, input_path);
        allocator.free(input_path);
    }

    const argv = [_][]const u8{
        // OpenSSL 3.6 rejects `-in` for `dgst`; the file is positional and
        // works on LibreSSL/OpenSSL 1.1+ as well.
        "openssl", "dgst", "-sha256", "-sign", key_path, input_path,
    };
    const result = std.process.run(allocator, io, .{
        .argv = &argv,
        .stdout_limit = .limited(16 * 1024),
        .stderr_limit = .limited(4 * 1024),
    }) catch return error.OpensslFailed;
    defer {
        allocator.free(result.stdout);
        allocator.free(result.stderr);
    }
    switch (result.term) {
        .exited => |code| if (code != 0) {
            core.logJson(.{
                .event = "push_fcm_openssl_failed",
                .exit = code,
                .err = std.mem.trim(u8, result.stderr, " \t\r\n"),
                .level = "warn",
            });
            return error.OpensslFailed;
        },
        else => return error.OpensslFailed,
    }
    return base64UrlEncode(allocator, result.stdout);
}

pub const FcmClient = struct {
    allocator: std.mem.Allocator,
    cache: TokenCache,

    pub fn init(allocator: std.mem.Allocator) FcmClient {
        return .{ .allocator = allocator, .cache = TokenCache.init(allocator) };
    }

    pub fn deinit(self: *FcmClient) void {
        self.cache.deinit();
    }

    pub fn invalidate(self: *FcmClient) void {
        self.cache.invalidate();
    }

    /// Access token for `firebase.messaging` (caller owns the returned slice).
    pub fn accessToken(self: *FcmClient, io: std.Io, cfg: PushConfig, now: i64) ![]u8 {
        if (self.cache.get(self.allocator, now)) |tok| return tok;
        // fetchToken caches the token (best-effort) and returns an owned copy.
        return self.fetchToken(io, cfg, now);
    }

    /// Fetch and cache a token. Returns an owned duplicate.
    fn fetchToken(self: *FcmClient, io: std.Io, cfg: PushConfig, now: i64) ![]u8 {
        var account = try loadServiceAccount(self.allocator, io, cfg);
        defer account.deinit(self.allocator);

        const claims = try fcmJwtClaimsAlloc(self.allocator, account.client_email, now);
        defer self.allocator.free(claims);
        const header_b64 = try base64UrlEncode(self.allocator, fcm_jwt_header);
        defer self.allocator.free(header_b64);
        const claims_b64 = try base64UrlEncode(self.allocator, claims);
        defer self.allocator.free(claims_b64);
        const signing_input = try std.fmt.allocPrint(self.allocator, "{s}.{s}", .{ header_b64, claims_b64 });
        defer self.allocator.free(signing_input);
        const signature = try signRs256(self.allocator, io, account.private_key, signing_input);
        defer self.allocator.free(signature);
        const assertion = try std.fmt.allocPrint(self.allocator, "{s}.{s}", .{ signing_input, signature });
        defer self.allocator.free(assertion);

        const form = try std.fmt.allocPrint(
            self.allocator,
            "grant_type=urn:ietf:params:oauth:grant-type:jwt-bearer&assertion={s}",
            .{assertion},
        );
        defer self.allocator.free(form);
        const form_path = try writePrivateTempFile(io, self.allocator, form);
        defer {
            deleteTempFile(io, form_path);
            self.allocator.free(form_path);
        }

        const headers = [_][]const u8{"Content-Type: application/x-www-form-urlencoded"};
        var resp = curlPostFile(self.allocator, io, account.token_uri, &headers, form_path, cfg, false) catch
            return error.FcmTokenRequestFailed;
        defer resp.deinit(self.allocator);
        if (resp.status < 200 or resp.status >= 300) {
            core.logJson(.{
                .event = "push_fcm_token_http_error",
                .status = resp.status,
                .body = truncateBody(resp.body),
                .level = "warn",
            });
            return error.FcmTokenRequestFailed;
        }

        const TokenResponse = struct {
            access_token: []const u8 = "",
            expires_in: i64 = 3600,
        };
        const parsed = std.json.parseFromSlice(TokenResponse, self.allocator, resp.body, .{ .ignore_unknown_fields = true }) catch
            return error.FcmTokenResponseInvalid;
        defer parsed.deinit();
        if (parsed.value.access_token.len == 0) return error.FcmTokenResponseInvalid;

        const owned = try self.allocator.dupe(u8, parsed.value.access_token);
        errdefer self.allocator.free(owned);
        // An absurdly short expires_in is not reusable; still return the token
        // for this single request (store itself frees it).
        self.cache.store(try self.allocator.dupe(u8, owned), parsed.value.expires_in, now) catch |err| switch (err) {
            error.TokenExpiredImmediately => {},
        };
        return owned;
    }

    pub fn send(self: *FcmClient, io: std.Io, cfg: PushConfig, payload: []const u8) !CurlResponse {
        const url = try std.fmt.allocPrint(
            self.allocator,
            "https://fcm.googleapis.com/v1/projects/{s}/messages:send",
            .{cfg.fcm_project_id},
        );
        defer self.allocator.free(url);

        var attempt: u8 = 0;
        while (attempt < 2) : (attempt += 1) {
            const access = try self.accessToken(io, cfg, core.unixNowSeconds());
            defer self.allocator.free(access);
            const auth = try std.fmt.allocPrint(self.allocator, "Authorization: Bearer {s}", .{access});
            defer self.allocator.free(auth);
            const headers = [_][]const u8{ auth, "Content-Type: application/json" };

            const body_path = try writePrivateTempFile(io, self.allocator, payload);
            defer {
                deleteTempFile(io, body_path);
                self.allocator.free(body_path);
            }
            var resp = curlPostFile(self.allocator, io, url, &headers, body_path, cfg, false) catch return error.FcmRequestFailed;
            if (resp.status == 401 and attempt == 0) {
                resp.deinit(self.allocator);
                self.invalidate();
                continue;
            }
            return resp;
        }
        return error.FcmRequestFailed;
    }
};

// ── APNs ────────────────────────────────────────────────────────

pub const ApnsClient = struct {
    allocator: std.mem.Allocator,
    cache: TokenCache,

    pub fn init(allocator: std.mem.Allocator) ApnsClient {
        return .{ .allocator = allocator, .cache = TokenCache.init(allocator) };
    }

    pub fn deinit(self: *ApnsClient) void {
        self.cache.deinit();
    }

    pub fn invalidate(self: *ApnsClient) void {
        self.cache.invalidate();
    }

    /// Provider JWT (caller owns the returned slice). Cached for ~50 minutes;
    /// Apple requires refreshing no more than once every 20 minutes and the
    /// token itself expires after 1 hour.
    pub fn accessToken(self: *ApnsClient, io: std.Io, cfg: PushConfig, now: i64) ![]u8 {
        if (self.cache.get(self.allocator, now)) |tok| return tok;
        const key_text = std.Io.Dir.cwd().readFileAlloc(io, cfg.apns_key_path, self.allocator, .limited(64 * 1024)) catch
            return error.ApnsKeyUnreadable;
        defer self.allocator.free(key_text);
        const secret = parseApnsKey(self.allocator, key_text) catch return error.ApnsKeyInvalid;
        const jwt = try apnsJwtFromKeyAlloc(self.allocator, secret, cfg.apns_key_id, cfg.apns_team_id, now);
        errdefer self.allocator.free(jwt);
        self.cache.store(try self.allocator.dupe(u8, jwt), 3000, now) catch |err| switch (err) {
            error.TokenExpiredImmediately => {},
        };
        return jwt;
    }

    pub fn deviceUrl(allocator: std.mem.Allocator, cfg: PushConfig, token: []const u8) ![]u8 {
        const host = if (cfg.apns_use_sandbox) "https://api.sandbox.push.apple.com" else "https://api.push.apple.com";
        return std.fmt.allocPrint(allocator, "{s}/3/device/{s}", .{ host, token });
    }

    pub fn send(self: *ApnsClient, io: std.Io, cfg: PushConfig, token: []const u8, payload: []const u8) !CurlResponse {
        const url = try deviceUrl(self.allocator, cfg, token);
        defer self.allocator.free(url);

        var attempt: u8 = 0;
        while (attempt < 2) : (attempt += 1) {
            const jwt = try self.accessToken(io, cfg, core.unixNowSeconds());
            defer self.allocator.free(jwt);
            const auth = try std.fmt.allocPrint(self.allocator, "authorization: bearer {s}", .{jwt});
            defer self.allocator.free(auth);
            const topic = try std.fmt.allocPrint(self.allocator, "apns-topic: {s}", .{cfg.apns_topic});
            defer self.allocator.free(topic);
            const headers = [_][]const u8{
                auth,                             topic,
                "apns-push-type: alert",          "apns-priority: 10",
                "content-type: application/json",
            };

            const body_path = try writePrivateTempFile(io, self.allocator, payload);
            defer {
                deleteTempFile(io, body_path);
                self.allocator.free(body_path);
            }
            var resp = curlPostFile(self.allocator, io, url, &headers, body_path, cfg, true) catch return error.ApnsRequestFailed;
            if (resp.status == 403 and attempt == 0 and std.mem.indexOf(u8, resp.body, "ExpiredProviderToken") != null) {
                resp.deinit(self.allocator);
                self.invalidate();
                continue;
            }
            return resp;
        }
        return error.ApnsRequestFailed;
    }
};

// ── Classification + delivery ───────────────────────────────────

pub const DeliveryKind = enum {
    delivered,
    unregistered,
    unauthorized,
    permanent_failure,
    transient_failure,
    skipped,
};

fn bodyHas(body: []const u8, needle: []const u8) bool {
    return std.mem.indexOf(u8, body, needle) != null;
}

pub fn classifyFcm(status: u16, body: []const u8) DeliveryKind {
    if (status >= 200 and status < 300) return .delivered;
    if (status == 401) return .unauthorized;
    if (status == 410) return .unregistered;
    if (status == 404) {
        // A wrong project path also returns 404 NOT_FOUND; only the explicit
        // FcmError code UNREGISTERED means the device token is dead.
        return if (bodyHas(body, "UNREGISTERED")) .unregistered else .permanent_failure;
    }
    if (status == 400) {
        if (bodyHas(body, "UNREGISTERED") or bodyHas(body, "NOT_FOUND")) return .unregistered;
        return .permanent_failure;
    }
    if (status == 429 or status >= 500) return .transient_failure;
    return .permanent_failure;
}

pub fn classifyApns(status: u16, body: []const u8) DeliveryKind {
    if (status >= 200 and status < 300) return .delivered;
    if (status == 410) return .unregistered;
    if (status == 400) {
        if (bodyHas(body, "BadDeviceToken") or bodyHas(body, "Unregistered")) return .unregistered;
        return .permanent_failure;
    }
    if (status == 403) {
        if (bodyHas(body, "ExpiredProviderToken")) return .unauthorized;
        return .permanent_failure;
    }
    if (status == 429 or status >= 500) return .transient_failure;
    return .permanent_failure;
}

fn truncateBody(body: []const u8) []const u8 {
    return if (body.len <= 160) body else body[0..160];
}

pub const DeliveryReport = struct {
    allocator: std.mem.Allocator,
    sent: u32 = 0,
    failed: u32 = 0,
    skipped: u32 = 0,
    transient: u32 = 0,
    /// Tokens the vendor declared permanently invalid. Owned strings.
    unregistered: std.ArrayList([]u8) = .empty,

    pub fn init(allocator: std.mem.Allocator) DeliveryReport {
        return .{ .allocator = allocator };
    }

    pub fn deinit(self: *DeliveryReport) void {
        for (self.unregistered.items) |t| self.allocator.free(t);
        self.unregistered.deinit(self.allocator);
    }

    fn addUnregistered(self: *DeliveryReport, token: []const u8) void {
        const copy = self.allocator.dupe(u8, token) catch return;
        self.unregistered.append(self.allocator, copy) catch self.allocator.free(copy);
    }

    /// Remove the queue item once every token reached a terminal state, or
    /// when at least one token was delivered (per-token retry is impossible
    /// with a single PGMQ message and re-sending would duplicate pushes).
    pub fn shouldAck(self: *const DeliveryReport) bool {
        return self.transient == 0 or self.sent > 0;
    }
};

pub const Dispatcher = struct {
    allocator: std.mem.Allocator,
    fcm: FcmClient,
    apns: ApnsClient,

    pub fn init(allocator: std.mem.Allocator) Dispatcher {
        return .{
            .allocator = allocator,
            .fcm = FcmClient.init(allocator),
            .apns = ApnsClient.init(allocator),
        };
    }

    pub fn deinit(self: *Dispatcher) void {
        self.fcm.deinit();
        self.apns.deinit();
    }

    /// Deliver one notification to every token whose platform maps to a
    /// configured vendor. Failures never propagate: they are counted in the
    /// report and logged.
    pub fn deliver(
        self: *Dispatcher,
        io: std.Io,
        cfg: PushConfig,
        tokens: anytype,
        n: Notification,
        report: *DeliveryReport,
    ) void {
        for (tokens) |device| {
            const vendor = vendorForPlatform(device.platform_id) orelse {
                report.skipped += 1;
                continue;
            };
            const kind = switch (vendor) {
                .fcm => self.deliverFcm(io, cfg, device.token, n),
                .apns => self.deliverApns(io, cfg, device.token, n),
            };
            switch (kind) {
                .delivered => {
                    report.sent += 1;
                    core.metricPushSent();
                },
                .skipped => report.skipped += 1,
                .unregistered => {
                    report.failed += 1;
                    report.addUnregistered(device.token);
                    core.metricPushFailed();
                    core.logJson(.{
                        .event = "push_vendor_token_unregistered",
                        .vendor = @tagName(vendor),
                        .platform_id = device.platform_id,
                        .level = "warn",
                    });
                },
                .transient_failure => {
                    report.failed += 1;
                    report.transient += 1;
                    core.metricPushFailed();
                },
                .unauthorized, .permanent_failure => {
                    report.failed += 1;
                    core.metricPushFailed();
                },
            }
        }
    }

    fn deliverFcm(self: *Dispatcher, io: std.Io, cfg: PushConfig, token: []const u8, n: Notification) DeliveryKind {
        if (!fcmConfigured(cfg)) return .skipped;
        const payload = buildFcmPayload(self.allocator, token, n) catch return .transient_failure;
        defer self.allocator.free(payload);
        var resp = self.fcm.send(io, cfg, payload) catch |err| {
            core.logJson(.{ .event = "push_fcm_request_failed", .err = @errorName(err), .level = "warn" });
            return .transient_failure;
        };
        defer resp.deinit(self.allocator);

        var kind = classifyFcm(resp.status, resp.body);
        if (kind == .unauthorized) {
            // Token was refreshed once inside `send`; still unauthorized means
            // the service account itself is rejected — not a device problem.
            kind = .permanent_failure;
        }
        if (kind != .delivered) {
            core.logJson(.{
                .event = "push_fcm_delivery_failed",
                .status = resp.status,
                .body = truncateBody(resp.body),
                .level = "warn",
            });
        }
        return kind;
    }

    fn deliverApns(self: *Dispatcher, io: std.Io, cfg: PushConfig, token: []const u8, n: Notification) DeliveryKind {
        if (!apnsConfigured(cfg)) return .skipped;
        const payload = buildApnsPayload(self.allocator, n) catch return .transient_failure;
        defer self.allocator.free(payload);
        var resp = self.apns.send(io, cfg, token, payload) catch |err| {
            core.logJson(.{ .event = "push_apns_request_failed", .err = @errorName(err), .level = "warn" });
            return .transient_failure;
        };
        defer resp.deinit(self.allocator);

        var kind = classifyApns(resp.status, resp.body);
        if (kind == .unauthorized) kind = .permanent_failure;
        if (kind != .delivered) {
            core.logJson(.{
                .event = "push_apns_delivery_failed",
                .status = resp.status,
                .body = truncateBody(resp.body),
                .level = "warn",
            });
        }
        return kind;
    }
};

// ============================================================
// Tests (no network, no filesystem, no subprocesses)
// ============================================================

test "vendor: platform routing follows OpenIM platform ids" {
    const testing = std.testing;
    try testing.expectEqual(Vendor.apns, vendorForPlatform(PlatformId.ios).?);
    try testing.expectEqual(Vendor.apns, vendorForPlatform(PlatformId.macos).?);
    try testing.expectEqual(Vendor.apns, vendorForPlatform(PlatformId.ipad).?);
    try testing.expectEqual(Vendor.fcm, vendorForPlatform(PlatformId.android).?);
    try testing.expectEqual(Vendor.fcm, vendorForPlatform(PlatformId.android_pad).?);
    try testing.expect(vendorForPlatform(PlatformId.web) == null);
    try testing.expect(vendorForPlatform(PlatformId.mini_web) == null);
    try testing.expect(vendorForPlatform(PlatformId.windows) == null);
    try testing.expect(vendorForPlatform(PlatformId.linux) == null);
    try testing.expect(vendorForPlatform(0) == null);
    try testing.expect(vendorForPlatform(999) == null);
}

test "vendor: config validation" {
    const testing = std.testing;
    const allocator = testing.allocator;

    // Defaults keep vendor delivery off and preserve the old timeout.
    const defaults = config_mod.defaultConfig().push;
    try testing.expectEqualStrings("", defaults.fcm_service_account_json);
    try testing.expectEqualStrings("", defaults.apns_key_path);
    try testing.expectEqual(@as(u32, 5000), defaults.vendor_timeout_ms);
    try testing.expect(!defaults.apns_use_sandbox);
    try testing.expect(!isVendorEnabled(defaults));

    // Empty config is valid (vendor delivery disabled).
    try validateConfig(allocator, .{});
    try testing.expect(!isVendorEnabled(.{}));

    // FCM needs the project id and parseable inline credentials.
    try testing.expectError(error.FcmConfigIncomplete, validateConfig(allocator, .{
        .fcm_service_account_json = "{\"client_email\":\"a@b.c\",\"private_key\":\"key\"}",
    }));
    try testing.expectError(error.FcmConfigIncomplete, validateConfig(allocator, .{
        .fcm_project_id = "proj",
        .fcm_service_account_json = "{\"client_email\":\"a@b.c\"}",
    }));
    try validateConfig(allocator, .{
        .fcm_project_id = "proj",
        .fcm_service_account_json = "{\"client_email\":\"a@b.c\",\"private_key\":\"key\"}",
    });
    // A path is accepted; the file is only read when a token is fetched.
    try validateConfig(allocator, .{
        .fcm_project_id = "proj",
        .fcm_service_account_json = "/run/secrets/fcm.json",
    });

    // APNs is all-or-nothing.
    try testing.expectError(error.ApnsConfigIncomplete, validateConfig(allocator, .{
        .apns_key_path = "/keys/AuthKey.p8",
    }));
    try validateConfig(allocator, .{
        .apns_key_path = "/keys/AuthKey.p8",
        .apns_key_id = "KEYID12345",
        .apns_team_id = "TEAM123456",
        .apns_topic = "com.example.im",
    });
    try testing.expect(isVendorEnabled(.{ .apns_key_path = "/keys/AuthKey.p8" }));

    // A zero timeout would stall the push worker forever.
    try testing.expectError(error.InvalidVendorTimeout, validateConfig(allocator, .{
        .apns_key_path = "/keys/AuthKey.p8",
        .apns_key_id = "K",
        .apns_team_id = "T",
        .apns_topic = "b",
        .vendor_timeout_ms = 0,
    }));
}

test "vendor: FCM payload JSON shape" {
    const testing = std.testing;
    const allocator = testing.allocator;
    const n = Notification{
        .title = "New Message",
        .body = "hello \"world\"",
        .conversation_id = "si_a_b",
        .server_msg_id = "srv-1",
        .sender_id = "a",
        .payload_json = "{\"seq\":1}",
    };
    const payload = try buildFcmPayload(allocator, "device-token", n);
    defer allocator.free(payload);

    const Parsed = struct {
        message: struct {
            token: []const u8,
            notification: struct { title: []const u8, body: []const u8 },
            data: struct {
                conversationID: []const u8,
                serverMsgID: []const u8,
                senderID: []const u8,
                payload: []const u8,
            },
            android: struct {
                priority: []const u8,
                notification: struct { sound: []const u8, channel_id: []const u8, notification_count: i32 },
            },
        },
    };
    const parsed = try std.json.parseFromSlice(Parsed, allocator, payload, .{});
    defer parsed.deinit();
    try testing.expectEqualStrings("device-token", parsed.value.message.token);
    try testing.expectEqualStrings("New Message", parsed.value.message.notification.title);
    try testing.expectEqualStrings("hello \"world\"", parsed.value.message.notification.body);
    try testing.expectEqualStrings("si_a_b", parsed.value.message.data.conversationID);
    try testing.expectEqualStrings("srv-1", parsed.value.message.data.serverMsgID);
    try testing.expectEqualStrings("a", parsed.value.message.data.senderID);
    try testing.expectEqualStrings("{\"seq\":1}", parsed.value.message.data.payload);
    try testing.expectEqualStrings("high", parsed.value.message.android.priority);
    try testing.expectEqualStrings("zim_messages", parsed.value.message.android.notification.channel_id);
    try testing.expectEqual(@as(i32, 1), parsed.value.message.android.notification.notification_count);
}

test "vendor: APNs payload JSON shape" {
    const testing = std.testing;
    const allocator = testing.allocator;
    const payload = try buildApnsPayload(allocator, .{
        .title = "New Message",
        .body = "hi",
        .badge = 7,
        .conversation_id = "si_a_b",
        .server_msg_id = "srv-2",
        .sender_id = "b",
        .payload_json = "{\"seq\":2}",
    });
    defer allocator.free(payload);

    const Parsed = struct {
        aps: struct {
            alert: struct { title: []const u8, body: []const u8 },
            sound: []const u8,
            badge: i32,
            @"mutable-content": u8,
        },
        conversationID: []const u8,
        serverMsgID: []const u8,
        senderID: []const u8,
        payload: []const u8,
    };
    const parsed = try std.json.parseFromSlice(Parsed, allocator, payload, .{});
    defer parsed.deinit();
    try testing.expectEqualStrings("New Message", parsed.value.aps.alert.title);
    try testing.expectEqualStrings("hi", parsed.value.aps.alert.body);
    try testing.expectEqualStrings("default", parsed.value.aps.sound);
    try testing.expectEqual(@as(i32, 7), parsed.value.aps.badge);
    try testing.expectEqual(@as(u8, 1), parsed.value.aps.@"mutable-content");
    try testing.expectEqualStrings("si_a_b", parsed.value.conversationID);
    try testing.expectEqualStrings("srv-2", parsed.value.serverMsgID);
    try testing.expectEqualStrings("b", parsed.value.senderID);
    try testing.expectEqualStrings("{\"seq\":2}", parsed.value.payload);
}

test "vendor: token cache expiry uses a 60s safety margin" {
    const testing = std.testing;
    const allocator = testing.allocator;

    try testing.expectEqual(@as(i64, 3540), TokenCache.lifetime(3600));
    try testing.expectEqual(@as(i64, 60), TokenCache.lifetime(120));
    try testing.expectEqual(@as(i64, 0), TokenCache.lifetime(30));
    try testing.expectEqual(@as(i64, 0), TokenCache.lifetime(0));
    try testing.expectEqual(@as(i64, 0), TokenCache.lifetime(-5));

    var cache = TokenCache.init(allocator);
    defer cache.deinit();
    try testing.expect(!cache.isFresh(1000));
    try testing.expect(cache.get(allocator, 1000) == null);

    try cache.store(try allocator.dupe(u8, "token-A"), 120, 1000);
    try testing.expect(cache.isFresh(1059));
    try testing.expect(!cache.isFresh(1060));
    const got = cache.get(allocator, 1059).?;
    try testing.expectEqualStrings("token-A", got);
    allocator.free(got);
    try testing.expect(cache.get(allocator, 1060) == null);

    // Replacing frees the previous generation.
    try cache.store(try allocator.dupe(u8, "token-B"), 3600, 2000);
    const got_b = cache.get(allocator, 2000).?;
    try testing.expectEqualStrings("token-B", got_b);
    allocator.free(got_b);

    cache.invalidate();
    try testing.expect(!cache.isFresh(2000));
    try testing.expect(cache.get(allocator, 2000) == null);

    // A token whose whole lifetime is inside the safety margin is not cached.
    try testing.expectError(error.TokenExpiredImmediately, cache.store(try allocator.dupe(u8, "tiny"), 1, 3000));
    try testing.expect(!cache.isFresh(3000));
}

test "vendor: FCM JWT header and claims shape" {
    const testing = std.testing;
    const allocator = testing.allocator;

    var header = try std.json.parseFromSlice(std.json.Value, allocator, fcm_jwt_header, .{});
    defer header.deinit();
    try testing.expectEqualStrings("RS256", header.value.object.get("alg").?.string);
    try testing.expectEqualStrings("JWT", header.value.object.get("typ").?.string);

    const claims_json = try fcmJwtClaimsAlloc(allocator, "svc@project.iam.gserviceaccount.com", 1_700_000_000);
    defer allocator.free(claims_json);
    const Claims = struct {
        iss: []const u8,
        scope: []const u8,
        aud: []const u8,
        iat: i64,
        exp: i64,
    };
    const claims = try std.json.parseFromSlice(Claims, allocator, claims_json, .{});
    defer claims.deinit();
    try testing.expectEqualStrings("svc@project.iam.gserviceaccount.com", claims.value.iss);
    try testing.expectEqualStrings("https://www.googleapis.com/auth/firebase.messaging", claims.value.scope);
    try testing.expectEqualStrings("https://oauth2.googleapis.com/token", claims.value.aud);
    try testing.expectEqual(@as(i64, 1_700_000_000), claims.value.iat);
    try testing.expectEqual(@as(i64, 1_700_003_600), claims.value.exp);
}

test "vendor: APNs JWT header/claims/signature are ES256" {
    const testing = std.testing;
    const allocator = testing.allocator;

    // Deterministic key pair: the test does not need production entropy.
    var seed: [EcdsaP256Sha256.KeyPair.seed_length]u8 = undefined;
    for (&seed, 0..) |*b, i| b.* = @intCast(i + 1);
    const kp = try EcdsaP256Sha256.KeyPair.generateDeterministic(seed);
    const secret = kp.secret_key.toBytes();

    const jwt = try apnsJwtFromKeyAlloc(allocator, secret, "KEYID12345", "TEAM123456", 1_700_000_000);
    defer allocator.free(jwt);

    var parts = std.mem.splitScalar(u8, jwt, '.');
    const header_b64 = parts.next().?;
    const claims_b64 = parts.next().?;
    const sig_b64 = parts.next().?;
    try testing.expect(parts.next() == null);

    const header_json = try base64UrlDecode(allocator, header_b64);
    defer allocator.free(header_json);
    try testing.expectEqualStrings("{\"alg\":\"ES256\",\"kid\":\"KEYID12345\"}", header_json);

    const claims_json = try base64UrlDecode(allocator, claims_b64);
    defer allocator.free(claims_json);
    const Claims = struct { iss: []const u8, iat: i64 };
    const claims = try std.json.parseFromSlice(Claims, allocator, claims_json, .{});
    defer claims.deinit();
    try testing.expectEqualStrings("TEAM123456", claims.value.iss);
    try testing.expectEqual(@as(i64, 1_700_000_000), claims.value.iat);

    const sig = try base64UrlDecode(allocator, sig_b64);
    defer allocator.free(sig);
    try testing.expectEqual(@as(usize, 64), sig.len);

    // Verify the raw r||s signature over `header.claims`.
    const signing_input = try std.fmt.allocPrint(allocator, "{s}.{s}", .{ header_b64, claims_b64 });
    defer allocator.free(signing_input);
    const signature = EcdsaP256Sha256.Signature.fromBytes(sig[0..64].*);
    try signature.verify(signing_input, kp.public_key);
}

test "vendor: APNs .p8 key parsing (PEM/PKCS#8/raw)" {
    const testing = std.testing;
    const allocator = testing.allocator;

    var seed: [32]u8 = undefined;
    for (&seed, 0..) |*b, i| b.* = @intCast((i * 3 + 5) & 0xff);
    const kp = try EcdsaP256Sha256.KeyPair.generateDeterministic(seed);
    const secret = kp.secret_key.toBytes();

    // Raw scalar.
    try testing.expectEqual(secret, try parseApnsKey(allocator, &secret));

    // Minimal SEC1/PKCS#8-ish wrapper: OCTET STRING (0x04, len 0x20) + key.
    var der: [64]u8 = undefined;
    const der_len = 4 + 32;
    der[0] = 0x30;
    der[1] = @intCast(der_len - 2);
    der[2] = 0x04;
    der[3] = 0x20;
    @memcpy(der[4..36], &secret);
    try testing.expectEqual(secret, try parseApnsKey(allocator, der[0..der_len]));

    // PEM: base64 of the same DER between the guards.
    const b64_len = std.base64.standard.Encoder.calcSize(der_len);
    const b64 = try allocator.alloc(u8, b64_len);
    defer allocator.free(b64);
    _ = std.base64.standard.Encoder.encode(b64, der[0..der_len]);
    const pem = try std.fmt.allocPrint(allocator, "-----BEGIN PRIVATE KEY-----\n{s}\n-----END PRIVATE KEY-----\n", .{b64});
    defer allocator.free(pem);
    try testing.expectEqual(secret, try parseApnsKey(allocator, pem));

    // Garbage must fail, not return a zero key.
    try testing.expectError(error.InvalidApnsKey, parseApnsKey(allocator, "not a key"));
}

test "vendor: oversized payloads are clipped without splitting UTF-8" {
    const testing = std.testing;
    const allocator = testing.allocator;

    // "ab€": the euro sign is 3 bytes; max=3 lands inside it → back to "ab".
    try testing.expectEqualStrings("ab", clipUtf8("ab€", 3));
    try testing.expectEqualStrings("ab€", clipUtf8("ab€", 5));
    try testing.expectEqualStrings("ab€", clipUtf8("ab€", 99));

    const big_body = try allocator.alloc(u8, max_vendor_body + 50);
    defer allocator.free(big_body);
    @memset(big_body, 'x');
    const big_payload = try allocator.alloc(u8, max_vendor_payload_json + 1);
    defer allocator.free(big_payload);
    @memset(big_payload, '{');

    const fcm = try buildFcmPayload(allocator, "tok", .{
        .title = "t",
        .body = big_body,
        .payload_json = big_payload,
    });
    defer allocator.free(fcm);
    try testing.expect(std.mem.indexOf(u8, fcm, big_payload) == null);
    try testing.expect(std.mem.indexOf(u8, fcm, big_body) == null);

    const apns = try buildApnsPayload(allocator, .{
        .title = "t",
        .body = big_body,
        .payload_json = big_payload,
    });
    defer allocator.free(apns);
    try testing.expect(std.mem.indexOf(u8, apns, big_payload) == null);
    try testing.expect(std.mem.indexOf(u8, apns, big_body) == null);
}

test "vendor: vendor response classification" {
    const testing = std.testing;
    try testing.expectEqual(DeliveryKind.delivered, classifyFcm(200, "{}"));
    try testing.expectEqual(DeliveryKind.unregistered, classifyFcm(404, "{\"error\":{\"status\":\"NOT_FOUND\",\"details\":[{\"errorCode\":\"UNREGISTERED\"}]}}"));
    try testing.expectEqual(DeliveryKind.permanent_failure, classifyFcm(404, "{\"error\":{\"status\":\"NOT_FOUND\"}}"));
    try testing.expectEqual(DeliveryKind.unregistered, classifyFcm(410, ""));
    try testing.expectEqual(DeliveryKind.unregistered, classifyFcm(400, "errorCode: UNREGISTERED"));
    try testing.expectEqual(DeliveryKind.permanent_failure, classifyFcm(400, "{\"error\":\"INVALID_ARGUMENT\"}"));
    try testing.expectEqual(DeliveryKind.unauthorized, classifyFcm(401, ""));
    try testing.expectEqual(DeliveryKind.transient_failure, classifyFcm(429, ""));
    try testing.expectEqual(DeliveryKind.transient_failure, classifyFcm(503, ""));

    try testing.expectEqual(DeliveryKind.delivered, classifyApns(200, ""));
    try testing.expectEqual(DeliveryKind.unregistered, classifyApns(410, "{\"reason\":\"Unregistered\"}"));
    try testing.expectEqual(DeliveryKind.unregistered, classifyApns(400, "{\"reason\":\"BadDeviceToken\"}"));
    try testing.expectEqual(DeliveryKind.permanent_failure, classifyApns(400, "{\"reason\":\"BadCollapseId\"}"));
    try testing.expectEqual(DeliveryKind.unauthorized, classifyApns(403, "{\"reason\":\"ExpiredProviderToken\"}"));
    try testing.expectEqual(DeliveryKind.permanent_failure, classifyApns(403, "{\"reason\":\"InvalidProviderToken\"}"));
    try testing.expectEqual(DeliveryKind.transient_failure, classifyApns(503, ""));
}
