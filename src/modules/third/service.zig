const std = @import("std");
const core = @import("core");
const model = @import("model.zig");
const persistence = @import("persistence.zig");
const presign = @import("storage/presign.zig");

pub const ThirdService = struct {
    allocator: std.mem.Allocator,
    pers: persistence.ThirdPersistence,
    storage_config: model.ObjectStorageConfig,
    storage_owned: bool = false,
    inited: bool,

    pub fn init(allocator: std.mem.Allocator) ThirdService {
        return .{
            .allocator = allocator,
            .pers = persistence.ThirdPersistence.init(allocator, null),
            .storage_config = undefined,
            .inited = false,
        };
    }

    pub fn deinit(self: *ThirdService) void {
        self.releaseStorageConfig();
    }

    fn releaseStorageConfig(self: *ThirdService) void {
        if (!self.storage_owned) return;
        const allocator = core.getGlobalAllocator();
        allocator.free(self.storage_config.endpoint);
        allocator.free(self.storage_config.access_key);
        allocator.free(self.storage_config.secret_key);
        allocator.free(self.storage_config.bucket);
        allocator.free(self.storage_config.region);
        allocator.free(self.storage_config.public_endpoint);
        self.storage_owned = false;
        self.inited = false;
    }

    pub fn initStorage(self: *ThirdService, cfg: model.ObjectStorageConfig, db: *@import("../../modules/db_postgres/service.zig").PostgresClient) !void {
        self.releaseStorageConfig();
        const allocator = core.getGlobalAllocator();
        const endpoint = try allocator.dupe(u8, cfg.endpoint);
        errdefer allocator.free(endpoint);
        const access_key = try allocator.dupe(u8, cfg.access_key);
        errdefer allocator.free(access_key);
        const secret_key = try allocator.dupe(u8, cfg.secret_key);
        errdefer allocator.free(secret_key);
        const bucket = try allocator.dupe(u8, cfg.bucket);
        errdefer allocator.free(bucket);
        const region = try allocator.dupe(u8, cfg.region);
        errdefer allocator.free(region);
        const public_endpoint = try allocator.dupe(u8, cfg.public_endpoint);
        errdefer allocator.free(public_endpoint);

        self.storage_config = .{
            .endpoint = endpoint,
            .access_key = access_key,
            .secret_key = secret_key,
            .bucket = bucket,
            .region = region,
            .use_ssl = cfg.use_ssl,
            .force_path_style = cfg.force_path_style,
            .public_endpoint = public_endpoint,
        };
        self.storage_owned = true;
        self.pers = persistence.ThirdPersistence.init(self.allocator, db);
        self.inited = true;
        std.log.info("Third module initialized with S3 object storage endpoint: {s} (path_style={}, public_endpoint={s})", .{ endpoint, cfg.force_path_style, public_endpoint });
    }

    pub fn isInited(self: *ThirdService) bool {
        return self.inited;
    }

    pub fn getConfig(self: *ThirdService) model.ObjectStorageConfig {
        return self.storage_config;
    }

    // ── FCM Token Management ─────────────────────────────────────

    pub fn saveFCMToken(self: *ThirdService, user_id: []const u8, platform_id: i32, fcm_token: []const u8) !void {
        return self.pers.saveFCMToken(user_id, platform_id, fcm_token);
    }

    pub fn getFCMToken(self: *ThirdService, user_id: []const u8, platform_id: i32) !?[]const u8 {
        return self.pers.getFCMToken(user_id, platform_id);
    }

    /// All device push tokens for a user (APNs/FCM selected by platform_id).
    /// Caller owns each token string and the slice.
    pub fn getDeviceTokens(self: *ThirdService, allocator: std.mem.Allocator, user_id: []const u8) ![]model.DeviceToken {
        return self.pers.getDeviceTokens(allocator, user_id);
    }

    pub fn deleteDeviceToken(self: *ThirdService, user_id: []const u8, token: []const u8) !void {
        return self.pers.deleteDeviceToken(user_id, token);
    }

    // ── Log Management ───────────────────────────────────────────

    pub fn saveLog(self: *ThirdService, user_id: []const u8, platform: i32, file_url: []const u8) !void {
        return self.pers.saveLog(user_id, platform, file_url);
    }

    pub fn searchLogs(self: *ThirdService, allocator: std.mem.Allocator, user_id: ?[]const u8, platform: ?i32, start_time: ?i64, end_time: ?i64, page_number: i32, show_number: i32) !model.SearchLogsResult {
        return self.pers.searchLogs(allocator, user_id, platform, start_time, end_time, page_number, show_number);
    }

    // ── Webhook Event Queue ──────────────────────────────────────

    pub fn queueWebhookEvent(self: *ThirdService, event_type: []const u8, payload: []const u8) !void {
        return self.pers.queueWebhookEvent(event_type, payload);
    }

    pub fn getPendingWebhookEvents(self: *ThirdService, allocator: std.mem.Allocator, limit: i32) !model.WebhookEventsResult {
        return self.pers.getPendingWebhookEvents(allocator, limit);
    }

    pub fn markWebhookEventDelivered(self: *ThirdService, event_id: i32) !void {
        return self.pers.markWebhookEventDelivered(event_id);
    }

    // ── S3-compatible presigned URL (AWS SigV4) ─────────────────
    //
    // Addressing is chosen by `force_path_style`:
    //   path-style:    scheme://host/bucket/key  (Host: host)
    //   virtual-host:  scheme://bucket.host/key  (Host: bucket.host)
    // `public_endpoint` overrides the host in both the URL and the signed
    // `Host` header so clients can reach storage through a NAT/proxy while the
    // server keeps using the internal endpoint.

    pub fn presignedUrl(self: *ThirdService, allocator: std.mem.Allocator, method: []const u8, object_key: []const u8, expiry_seconds: u32) ![]const u8 {
        const signed = try presign.presignAt(allocator, self.storage_config, method, object_key, expiry_seconds, core.unixNowSeconds());
        return signed.takeUrl(allocator);
    }

    pub fn accessUrl(self: *ThirdService, allocator: std.mem.Allocator, object_key: []const u8, expiry_seconds: u32) ![]const u8 {
        return self.presignedUrl(allocator, "GET", object_key, expiry_seconds);
    }

    // ── Multipart upload (server-executed S3 calls via curl) ─────────
    //
    // Flow: initiate (returns uploadId) → per-part presigned PUTs via
    // presignedPartUrl (client uploads bytes directly to storage) →
    // complete with the collected part ETags. Initiate/complete/abort
    // are signed header-auth requests this service executes itself
    // through curl (the codebase's established subprocess pattern);
    // secrets travel in a 0600 --config file, never argv.

    pub const PartETag = struct {
        part_number: i32,
        e_tag: []const u8,
    };

    /// Recommended part size: at least the S3 5 MiB floor, growing so a
    /// file never needs more than 10 000 parts (also the part_limit cap).
    pub fn calcPartSize(file_size: i64) i64 {
        const min_part: i64 = 5 * 1024 * 1024;
        if (file_size <= min_part) return min_part;
        const max_parts: i64 = 10_000;
        const by_count = @divTrunc(file_size + max_parts - 1, max_parts);
        return @max(min_part, by_count);
    }

    pub fn presignedPartUrl(self: *ThirdService, allocator: std.mem.Allocator, object_key: []const u8, upload_id: []const u8, part_number: i32, expiry_seconds: u32) ![]const u8 {
        if (!self.inited) return error.StorageNotInited;
        const signed = try presign.presignPartAt(allocator, self.storage_config, object_key, upload_id, part_number, expiry_seconds, core.unixNowSeconds());
        return signed.takeUrl(allocator);
    }

    pub fn initiateMultipartUpload(self: *ThirdService, allocator: std.mem.Allocator, object_key: []const u8) ![]u8 {
        if (!self.inited) return error.StorageNotInited;
        const signed = try presign.signServerRequestAt(allocator, self.storage_config, "POST", object_key, &.{.{ .name = "uploads", .value = "" }}, "", core.unixNowSeconds());
        defer signed.deinit(allocator);

        var resp = try self.curlSigned(allocator, "POST", signed, "", &.{});
        defer resp.deinit(allocator);
        if (resp.status != 200) {
            core.logJson(.{ .event = "s3_initiate_failed", .module = "third", .level = "warn", .status = resp.status, .body = resp.body[0..@min(resp.body.len, 200)] });
            return error.StorageRequestFailed;
        }
        const upload_id = extractXmlTag(allocator, resp.body, "UploadId") orelse return error.MalformedStorageResponse;
        return upload_id;
    }

    pub fn completeMultipartUpload(self: *ThirdService, allocator: std.mem.Allocator, object_key: []const u8, upload_id: []const u8, parts: []const PartETag) !void {
        if (!self.inited) return error.StorageNotInited;
        // S3 requires parts sorted by part number.
        const sorted = try allocator.dupe(PartETag, parts);
        defer allocator.free(sorted);
        var i: usize = 1;
        while (i < sorted.len) : (i += 1) {
            var j = i;
            while (j > 0 and sorted[j - 1].part_number > sorted[j].part_number) : (j -= 1) {
                const tmp = sorted[j - 1];
                sorted[j - 1] = sorted[j];
                sorted[j] = tmp;
            }
        }

        var xml: std.Io.Writer.Allocating = .init(allocator);
        errdefer xml.deinit();
        try xml.writer.writeAll("<?xml version=\"1.0\" encoding=\"UTF-8\"?><CompleteMultipartUpload>");
        for (sorted) |p| {
            const etag = try normalizeETag(allocator, p.e_tag);
            defer allocator.free(etag);
            try xml.writer.print("<Part><PartNumber>{d}</PartNumber><ETag>{s}</ETag></Part>", .{ p.part_number, etag });
        }
        try xml.writer.writeAll("</CompleteMultipartUpload>");
        const body = xml.toOwnedSlice() catch return error.OutOfMemory;
        defer allocator.free(body);

        const signed = try presign.signServerRequestAt(allocator, self.storage_config, "POST", object_key, &.{.{ .name = "uploadId", .value = upload_id }}, body, core.unixNowSeconds());
        defer signed.deinit(allocator);

        var resp = try self.curlSigned(allocator, "POST", signed, body, &.{"Content-Type: application/xml"});
        defer resp.deinit(allocator);
        // S3 multipart complete can answer 200 with an embedded <Error>
        // (async assembly failures) — treat that as failure too.
        if (resp.status != 200 or std.mem.indexOf(u8, resp.body, "<Error>") != null) {
            core.logJson(.{ .event = "s3_complete_failed", .module = "third", .level = "warn", .status = resp.status, .body = resp.body[0..@min(resp.body.len, 200)] });
            return error.StorageRequestFailed;
        }
    }

    pub fn abortMultipartUpload(self: *ThirdService, allocator: std.mem.Allocator, object_key: []const u8, upload_id: []const u8) !void {
        if (!self.inited) return error.StorageNotInited;
        const signed = try presign.signServerRequestAt(allocator, self.storage_config, "DELETE", object_key, &.{.{ .name = "uploadId", .value = upload_id }}, "", core.unixNowSeconds());
        defer signed.deinit(allocator);

        var resp = try self.curlSigned(allocator, "DELETE", signed, "", &.{});
        defer resp.deinit(allocator);
        if (resp.status != 204 and resp.status != 200) {
            core.logJson(.{ .event = "s3_abort_failed", .module = "third", .level = "warn", .status = resp.status, .body = resp.body[0..@min(resp.body.len, 200)] });
            return error.StorageRequestFailed;
        }
    }

    const CurlResponse = struct {
        status: u16,
        body: []u8,

        fn deinit(self: *CurlResponse, allocator: std.mem.Allocator) void {
            allocator.free(self.body);
        }
    };

    /// Execute one signed server-side S3 request through curl. The body
    /// (possibly empty) goes via a 0600 temp file and the auth headers
    /// via a 0600 --config file; nothing secret touches argv.
    fn curlSigned(self: *ThirdService, allocator: std.mem.Allocator, method: []const u8, signed: presign.ServerRequest, body: []const u8, extra_headers: []const []const u8) !CurlResponse {
        _ = self;
        const io = core.getIo();

        const body_path = try core.writePrivateTempFile(io, allocator, body);
        defer {
            core.deletePrivateTempFile(io, body_path);
            allocator.free(body_path);
        }
        const data_arg = try std.fmt.allocPrint(allocator, "@{s}", .{body_path});
        defer allocator.free(data_arg);

        var headers = std.ArrayList([]const u8).empty;
        defer headers.deinit(allocator);
        const auth_header = try std.fmt.allocPrint(allocator, "Authorization: {s}", .{signed.authorization});
        defer allocator.free(auth_header);
        const date_header = try std.fmt.allocPrint(allocator, "X-Amz-Date: {s}", .{signed.amz_date});
        defer allocator.free(date_header);
        const sha_header = try std.fmt.allocPrint(allocator, "X-Amz-Content-Sha256: {s}", .{signed.content_sha256});
        defer allocator.free(sha_header);
        try headers.appendSlice(allocator, &.{ auth_header, date_header, sha_header });
        try headers.appendSlice(allocator, extra_headers);

        const cfg_path = try core.writeCurlHeaderConfig(io, allocator, headers.items);
        defer {
            core.deletePrivateTempFile(io, cfg_path);
            allocator.free(cfg_path);
        }
        const cfg_arg = try std.fmt.allocPrint(allocator, "{s}", .{cfg_path});
        defer allocator.free(cfg_arg);

        const argv = [_][]const u8{
            "curl",       "-sS",   "--connect-timeout", "3",
            "--max-time", "30",    "-w",                "\n%{http_code}",
            "-X",         method,  "--data-binary",     data_arg,
            "--config",   cfg_arg, signed.url,
        };
        const result = std.process.run(allocator, io, .{
            .argv = &argv,
            .stdout_limit = .limited(1024 * 1024),
            .stderr_limit = .limited(4 * 1024),
        }) catch return error.StorageRequestFailed;
        defer {
            allocator.free(result.stdout);
            allocator.free(result.stderr);
        }
        switch (result.term) {
            .exited => |code| if (code != 0) {
                core.logJson(.{ .event = "s3_curl_failed", .module = "third", .level = "warn", .exit = code, .err = std.mem.trim(u8, result.stderr, " \t\r\n") });
                return error.StorageRequestFailed;
            },
            else => return error.StorageRequestFailed,
        }
        const split = std.mem.lastIndexOfScalar(u8, result.stdout, '\n') orelse return error.MalformedStorageResponse;
        const status = std.fmt.parseInt(u16, std.mem.trim(u8, result.stdout[split + 1 ..], " \t\r\n"), 10) catch return error.MalformedStorageResponse;
        const resp_body = try allocator.dupe(u8, std.mem.trimEnd(u8, result.stdout[0..split], " \t\r\n"));
        return .{ .status = status, .body = resp_body };
    }
};

fn xmlEscape(allocator: std.mem.Allocator, s: []const u8) ![]u8 {
    var out = std.ArrayList(u8).empty;
    errdefer out.deinit(allocator);
    for (s) |ch| {
        switch (ch) {
            '&' => try out.appendSlice(allocator, "&amp;"),
            '<' => try out.appendSlice(allocator, "&lt;"),
            '>' => try out.appendSlice(allocator, "&gt;"),
            '"' => try out.appendSlice(allocator, "&quot;"),
            '\'' => try out.appendSlice(allocator, "&apos;"),
            else => try out.append(allocator, ch),
        }
    }
    return out.toOwnedSlice(allocator);
}

/// ETags arrive quoted (HTTP header form) or bare; the complete XML
/// wants them quoted.
fn normalizeETag(allocator: std.mem.Allocator, e_tag: []const u8) ![]u8 {
    const trimmed = std.mem.trim(u8, e_tag, " \t\r\n");
    const inner = if (trimmed.len >= 2 and trimmed[0] == '"' and trimmed[trimmed.len - 1] == '"')
        trimmed[1 .. trimmed.len - 1]
    else
        trimmed;
    const escaped = try xmlEscape(allocator, inner);
    defer allocator.free(escaped);
    return std.fmt.allocPrint(allocator, "\"{s}\"", .{escaped});
}

fn extractXmlTag(allocator: std.mem.Allocator, body: []const u8, tag: []const u8) ?[]u8 {
    const open = std.fmt.allocPrint(allocator, "<{s}>", .{tag}) catch return null;
    defer allocator.free(open);
    const close = std.fmt.allocPrint(allocator, "</{s}>", .{tag}) catch return null;
    defer allocator.free(close);
    const start = (std.mem.indexOf(u8, body, open) orelse return null) + open.len;
    const end = std.mem.indexOfPos(u8, body, start, close) orelse return null;
    return allocator.dupe(u8, body[start..end]) catch null;
}
