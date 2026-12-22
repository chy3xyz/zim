const std = @import("std");
const model = @import("model.zig");

/// A fully built SigV4 presigned request plus the pieces that were signed.
/// `host`/`canonical_uri`/`canonical_request` exist so callers (and tests) can
/// assert that the URL and the signature cover the exact same host and path.
pub const PresignedRequest = struct {
    url: []u8,
    host: []u8,
    canonical_uri: []u8,
    canonical_request: []u8,

    pub fn deinit(self: PresignedRequest, allocator: std.mem.Allocator) void {
        allocator.free(self.url);
        allocator.free(self.host);
        allocator.free(self.canonical_uri);
        allocator.free(self.canonical_request);
    }

    /// Hand ownership of the URL to the caller. The signature/debug buffers are
    /// released because only the URL survives the request.
    pub fn takeUrl(self: PresignedRequest, allocator: std.mem.Allocator) []u8 {
        allocator.free(self.host);
        allocator.free(self.canonical_uri);
        allocator.free(self.canonical_request);
        return self.url;
    }
};

pub const UtcTime = struct {
    year: u16,
    month: u4,
    day: u5,
    hour: u5,
    minute: u6,
    second: u6,
};

pub fn utcTime(unix_seconds: i64) UtcTime {
    const secs: u64 = @intCast(@max(unix_seconds, 0));
    const epoch_sec = std.time.epoch.EpochSeconds{ .secs = secs };
    const epoch_day = epoch_sec.getEpochDay();
    const year_day = epoch_day.calculateYearDay();
    const month_day = year_day.calculateMonthDay();
    const day_seconds = epoch_sec.getDaySeconds();
    return .{
        .year = year_day.year,
        .month = month_day.month.numeric(),
        .day = month_day.day_index + 1,
        .hour = day_seconds.getHoursIntoDay(),
        .minute = day_seconds.getMinutesIntoHour(),
        .second = day_seconds.getSecondsIntoMinute(),
    };
}

fn hmacSha256(allocator: std.mem.Allocator, key: []const u8, data: []const u8) ![]u8 {
    var out: [std.crypto.auth.hmac.sha2.HmacSha256.mac_length]u8 = undefined;
    std.crypto.auth.hmac.sha2.HmacSha256.create(&out, data, key);
    return try allocator.dupe(u8, &out);
}

fn sha256Hex(data: []const u8) [64]u8 {
    var hash: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(data, &hash, .{});
    return std.fmt.bytesToHex(hash, .lower);
}

/// RFC 3986 percent-encoding. Path segments keep `/`; query values do not.
fn uriEncode(allocator: std.mem.Allocator, input: []const u8, encode_slash: bool) ![]u8 {
    const hex = "0123456789ABCDEF";
    var out = std.ArrayList(u8).empty;
    errdefer out.deinit(allocator);
    for (input) |c| {
        const unreserved = switch (c) {
            'A'...'Z', 'a'...'z', '0'...'9', '-', '.', '_', '~' => true,
            else => false,
        };
        if (unreserved or (!encode_slash and c == '/')) {
            try out.append(allocator, c);
        } else {
            try out.append(allocator, '%');
            try out.append(allocator, hex[c >> 4]);
            try out.append(allocator, hex[c & 0x0f]);
        }
    }
    return out.toOwnedSlice(allocator);
}

/// Endpoints are configured as `host[:port]` (with `use_ssl` choosing the
/// scheme), but tolerate a pasted URL or trailing slash.
fn normalizeHost(raw: []const u8) []const u8 {
    var host = std.mem.trim(u8, raw, " \t\r\n");
    if (std.mem.indexOf(u8, host, "://")) |scheme_end| {
        host = host[scheme_end + 3 ..];
    }
    host = std.mem.trimEnd(u8, host, "/");
    return host;
}

/// The host used both in the URL authority and in the signed `Host` header.
/// `public_endpoint` wins so presigned URLs can point at a client-reachable
/// address (NAT/proxy) while the server itself talks to `endpoint`.
pub fn requestHost(allocator: std.mem.Allocator, cfg: model.ObjectStorageConfig) ![]u8 {
    const raw = if (cfg.public_endpoint.len > 0) cfg.public_endpoint else cfg.endpoint;
    const base = normalizeHost(raw);
    if (base.len == 0) return error.EmptyStorageEndpoint;
    if (cfg.force_path_style) return allocator.dupe(u8, base);
    if (cfg.bucket.len == 0) return error.EmptyStorageBucket;
    return std.fmt.allocPrint(allocator, "{s}.{s}", .{ cfg.bucket, base });
}

/// Path-style: `/bucket/key`. Virtual-host: `/key` (the bucket lives in Host).
fn canonicalUri(allocator: std.mem.Allocator, cfg: model.ObjectStorageConfig, object_key: []const u8) ![]u8 {
    const key = std.mem.trimStart(u8, object_key, "/");
    const encoded_key = try uriEncode(allocator, key, false);
    defer allocator.free(encoded_key);
    if (cfg.force_path_style) {
        const encoded_bucket = try uriEncode(allocator, cfg.bucket, false);
        defer allocator.free(encoded_bucket);
        return std.fmt.allocPrint(allocator, "/{s}/{s}", .{ encoded_bucket, encoded_key });
    }
    return std.fmt.allocPrint(allocator, "/{s}", .{encoded_key});
}

/// Deterministic SigV4 presign. `now_unix` is explicit so tests can pin
/// X-Amz-Date; the service passes `core.unixNowSeconds()`.
pub fn presignAt(
    allocator: std.mem.Allocator,
    cfg: model.ObjectStorageConfig,
    method: []const u8,
    object_key: []const u8,
    expiry_seconds: u32,
    now_unix: i64,
) !PresignedRequest {
    return presignInternal(allocator, cfg, method, object_key, expiry_seconds, now_unix, null);
}

/// Presigned PUT URL for one multipart part. `extra_query` (partNumber +
/// uploadId) joins the canonical query string: ASCII sort puts the
/// X-Amz-* params first, then partNumber, then uploadId.
pub fn presignPartAt(
    allocator: std.mem.Allocator,
    cfg: model.ObjectStorageConfig,
    object_key: []const u8,
    upload_id: []const u8,
    part_number: i32,
    expiry_seconds: u32,
    now_unix: i64,
) !PresignedRequest {
    const encoded_id = try uriEncode(allocator, upload_id, true);
    defer allocator.free(encoded_id);
    const extra = try std.fmt.allocPrint(allocator, "partNumber={d}&uploadId={s}", .{ part_number, encoded_id });
    defer allocator.free(extra);
    return presignInternal(allocator, cfg, "PUT", object_key, expiry_seconds, now_unix, extra);
}

fn presignInternal(
    allocator: std.mem.Allocator,
    cfg: model.ObjectStorageConfig,
    method: []const u8,
    object_key: []const u8,
    expiry_seconds: u32,
    now_unix: i64,
    extra_query: ?[]const u8,
) !PresignedRequest {
    const t = utcTime(now_unix);

    var date_buf: [8]u8 = undefined;
    const date_str = try std.fmt.bufPrint(&date_buf, "{d:0>4}{d:0>2}{d:0>2}", .{ t.year, t.month, t.day });

    var time_buf: [16]u8 = undefined;
    const time_str = try std.fmt.bufPrint(&time_buf, "{s}T{d:0>2}{d:0>2}{d:0>2}Z", .{ date_str, t.hour, t.minute, t.second });

    const host = try requestHost(allocator, cfg);
    errdefer allocator.free(host);

    const canonical_uri = try canonicalUri(allocator, cfg, object_key);
    errdefer allocator.free(canonical_uri);

    const credential_scope = try std.fmt.allocPrint(allocator, "{s}/{s}/s3/aws4_request", .{ date_str, cfg.region });
    defer allocator.free(credential_scope);

    const credential = try std.fmt.allocPrint(allocator, "{s}/{s}", .{ cfg.access_key, credential_scope });
    defer allocator.free(credential);
    // Canonical query values must be RFC 3986 encoded (`/` → `%2F`), unlike
    // the canonical URI where `/` is a path separator.
    const credential_encoded = try uriEncode(allocator, credential, true);
    defer allocator.free(credential_encoded);

    const query_str = try std.fmt.allocPrint(allocator, "X-Amz-Algorithm=AWS4-HMAC-SHA256&X-Amz-Credential={s}&X-Amz-Date={s}&X-Amz-Expires={d}&X-Amz-SignedHeaders=host", .{
        credential_encoded, time_str, expiry_seconds,
    });
    defer allocator.free(query_str);
    const full_query = if (extra_query) |extra| blk: {
        const combined = try std.fmt.allocPrint(allocator, "{s}&{s}", .{ query_str, extra });
        break :blk combined;
    } else q: {
        break :q try allocator.dupe(u8, query_str);
    };
    defer allocator.free(full_query);

    const canonical_request = try std.fmt.allocPrint(allocator, "{s}\n{s}\n{s}\nhost:{s}\n\nhost\nUNSIGNED-PAYLOAD", .{
        method, canonical_uri, full_query, host,
    });
    errdefer allocator.free(canonical_request);

    const canonical_hash_hex = sha256Hex(canonical_request);

    const string_to_sign = try std.fmt.allocPrint(allocator, "AWS4-HMAC-SHA256\n{s}\n{s}\n{s}", .{
        time_str, credential_scope, &canonical_hash_hex,
    });
    defer allocator.free(string_to_sign);

    const aws4_key = try std.fmt.allocPrint(allocator, "AWS4{s}", .{cfg.secret_key});
    defer allocator.free(aws4_key);

    const k_date = try hmacSha256(allocator, aws4_key, date_str);
    defer allocator.free(k_date);
    const k_region = try hmacSha256(allocator, k_date, cfg.region);
    defer allocator.free(k_region);
    const k_service = try hmacSha256(allocator, k_region, "s3");
    defer allocator.free(k_service);
    const k_signing = try hmacSha256(allocator, k_service, "aws4_request");
    defer allocator.free(k_signing);

    const signature = try hmacSha256(allocator, k_signing, string_to_sign);
    defer allocator.free(signature);
    const sig_hex = std.fmt.bytesToHex(signature[0..32], .lower);

    const scheme = if (cfg.use_ssl) "https" else "http";
    const url = try std.fmt.allocPrint(allocator, "{s}://{s}{s}?{s}&X-Amz-Signature={s}", .{
        scheme, host, canonical_uri, full_query, &sig_hex,
    });

    return .{
        .url = url,
        .host = host,
        .canonical_uri = canonical_uri,
        .canonical_request = canonical_request,
    };
}

// ── Server-side SigV4 request signing (multipart initiate/complete/abort) ──
//
// Presigning covers client-executed requests; multipart *initiate* and
// *complete* are server-executed S3 calls (the client never holds the
// secret), so they use header auth instead: Authorization + X-Amz-Date +
// X-Amz-Content-Sha256 over(host;x-amz-content-sha256;x-amz-date). The
// caller runs the request (curl in third/service.zig) against the
// INTERNAL endpoint — `public_endpoint` is a client-facing override and
// must never redirect server-side calls.

pub const ServerRequest = struct {
    url: []u8,
    authorization: []u8,
    amz_date: []u8,
    content_sha256: []u8,

    pub fn deinit(self: ServerRequest, allocator: std.mem.Allocator) void {
        allocator.free(self.url);
        allocator.free(self.authorization);
        allocator.free(self.amz_date);
        allocator.free(self.content_sha256);
    }
};

pub const QueryParam = struct {
    name: []const u8,
    value: []const u8 = "",
};

fn formatAmzDates(now_unix: i64) struct { date: [8]u8, time: [16]u8, date_len: usize, time_len: usize } {
    const t = utcTime(now_unix);
    var date_buf: [8]u8 = undefined;
    const date_str = std.fmt.bufPrint(&date_buf, "{d:0>4}{d:0>2}{d:0>2}", .{ t.year, t.month, t.day }) catch unreachable;
    var time_buf: [16]u8 = undefined;
    const time_str = std.fmt.bufPrint(&time_buf, "{s}T{d:0>2}{d:0>2}{d:0>2}Z", .{ date_str, t.hour, t.minute, t.second }) catch unreachable;
    return .{ .date = date_buf, .time = time_buf, .date_len = date_str.len, .time_len = time_str.len };
}

fn internalHost(allocator: std.mem.Allocator, cfg: model.ObjectStorageConfig) ![]u8 {
    const base = normalizeHost(cfg.endpoint);
    if (base.len == 0) return error.EmptyStorageEndpoint;
    if (cfg.force_path_style) return allocator.dupe(u8, base);
    if (cfg.bucket.len == 0) return error.EmptyStorageBucket;
    return std.fmt.allocPrint(allocator, "{s}.{s}", .{ cfg.bucket, base });
}

pub fn signServerRequestAt(
    allocator: std.mem.Allocator,
    cfg: model.ObjectStorageConfig,
    method: []const u8,
    object_key: []const u8,
    query: []const QueryParam,
    payload: []const u8,
    now_unix: i64,
) !ServerRequest {
    const dates = formatAmzDates(now_unix);
    const date_str = dates.date[0..dates.date_len];
    const time_str = dates.time[0..dates.time_len];

    const host = try internalHost(allocator, cfg);
    defer allocator.free(host);
    const canonical_uri = try canonicalUri(allocator, cfg, object_key);
    defer allocator.free(canonical_uri);

    // Canonical query: encoded name=value pairs sorted by name (empty
    // value renders as `name=`, e.g. the `uploads` initiate marker).
    const EncodedPair = struct { name: []u8, value: []u8 };
    var pairs = allocator.alloc(EncodedPair, query.len) catch return error.OutOfMemory;
    var filled: usize = 0;
    errdefer {
        for (pairs[0..filled]) |p| {
            allocator.free(p.name);
            allocator.free(p.value);
        }
        allocator.free(pairs);
    }
    for (query, 0..) |q, i| {
        pairs[i] = .{
            .name = try uriEncode(allocator, q.name, true),
            .value = try uriEncode(allocator, q.value, true),
        };
        filled = i + 1;
    }
    // Insertion sort by encoded name (query lists here are 1-2 entries).
    var i: usize = 1;
    while (i < pairs.len) : (i += 1) {
        var j = i;
        while (j > 0 and std.mem.order(u8, pairs[j - 1].name, pairs[j].name) == .gt) : (j -= 1) {
            const tmp = pairs[j - 1];
            pairs[j - 1] = pairs[j];
            pairs[j] = tmp;
        }
    }
    var canonical_query = std.ArrayList(u8).empty;
    errdefer canonical_query.deinit(allocator);
    for (pairs, 0..) |p, idx| {
        if (idx > 0) try canonical_query.append(allocator, '&');
        try canonical_query.appendSlice(allocator, p.name);
        try canonical_query.append(allocator, '=');
        try canonical_query.appendSlice(allocator, p.value);
    }
    const query_str = try canonical_query.toOwnedSlice(allocator);
    defer allocator.free(query_str);

    const credential_scope = try std.fmt.allocPrint(allocator, "{s}/{s}/s3/aws4_request", .{ date_str, cfg.region });
    defer allocator.free(credential_scope);

    const payload_hash = sha256Hex(payload);
    const payload_hash_str = payload_hash[0..];
    const canonical_headers = try std.fmt.allocPrint(allocator, "host:{s}\nx-amz-content-sha256:{s}\nx-amz-date:{s}\n", .{ host, payload_hash_str, time_str });
    defer allocator.free(canonical_headers);

    const canonical_request = try std.fmt.allocPrint(allocator, "{s}\n{s}\n{s}\n{s}\nhost;x-amz-content-sha256;x-amz-date\n{s}", .{
        method, canonical_uri, query_str, canonical_headers, payload_hash_str,
    });
    errdefer allocator.free(canonical_request);
    const canonical_hash_hex = sha256Hex(canonical_request);
    allocator.free(canonical_request);

    const string_to_sign = try std.fmt.allocPrint(allocator, "AWS4-HMAC-SHA256\n{s}\n{s}\n{s}", .{
        time_str, credential_scope, &canonical_hash_hex,
    });
    defer allocator.free(string_to_sign);

    const aws4_key = try std.fmt.allocPrint(allocator, "AWS4{s}", .{cfg.secret_key});
    defer allocator.free(aws4_key);
    const k_date = try hmacSha256(allocator, aws4_key, date_str);
    defer allocator.free(k_date);
    const k_region = try hmacSha256(allocator, k_date, cfg.region);
    defer allocator.free(k_region);
    const k_service = try hmacSha256(allocator, k_region, "s3");
    defer allocator.free(k_service);
    const k_signing = try hmacSha256(allocator, k_service, "aws4_request");
    defer allocator.free(k_signing);
    const signature = try hmacSha256(allocator, k_signing, string_to_sign);
    defer allocator.free(signature);
    const sig_hex = std.fmt.bytesToHex(signature[0..32], .lower);

    const authorization = try std.fmt.allocPrint(allocator, "AWS4-HMAC-SHA256 Credential={s}/{s}, SignedHeaders=host;x-amz-content-sha256;x-amz-date, Signature={s}", .{ cfg.access_key, credential_scope, &sig_hex });
    errdefer allocator.free(authorization);

    const scheme = if (cfg.use_ssl) "https" else "http";
    const url = if (query_str.len > 0)
        try std.fmt.allocPrint(allocator, "{s}://{s}{s}?{s}", .{ scheme, host, canonical_uri, query_str })
    else
        try std.fmt.allocPrint(allocator, "{s}://{s}{s}", .{ scheme, host, canonical_uri });
    errdefer allocator.free(url);

    const amz_date = try allocator.dupe(u8, time_str);
    errdefer allocator.free(amz_date);
    const content_sha256 = try allocator.dupe(u8, payload_hash_str);
    errdefer allocator.free(content_sha256);

    for (pairs) |p| {
        allocator.free(p.name);
        allocator.free(p.value);
    }
    allocator.free(pairs);
    return .{
        .url = url,
        .authorization = authorization,
        .amz_date = amz_date,
        .content_sha256 = content_sha256,
    };
}
