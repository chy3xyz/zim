// Domain handlers split from gateway/handlers.zig.
// Handler bodies are verbatim copies; routes live in ../handlers.zig.
// File: third.zig

const std = @import("std");
const core = @import("core");
const zmodu = @import("zmodu");
const http = zmodu.http;
const third_mod = @import("../../third/api.zig");
const user_mod = @import("../../user/api.zig");
const dto = @import("../dto.zig");
const GatewayRoutes = @import("../handlers.zig").GatewayRoutes;
const helpers = @import("helpers.zig");
const sendOk = helpers.sendOk;
const sendFail = helpers.sendFail;

/// Accept both epoch seconds and epoch milliseconds from admin clients.
fn toEpochSeconds(v: ?i64) ?i64 {
    const x = v orelse return null;
    return if (x > 100_000_000_000) @divTrunc(x, 1000) else x;
}

pub fn handleFCMUpdateToken(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const FCMReq = struct {
        userID: []const u8,
        platformID: i32,
        fcmToken: []const u8,
    };
    const req = ctx.bindJson(FCMReq) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    third_mod.saveFCMToken(req.userID, req.platformID, req.fcmToken) catch |err| {
        return sendFail(ctx, core.ErrorCode.fcm_update_token, @errorName(err));
    };
    return sendOk(ctx, null);
}

pub fn handleObjectAccessUrl(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const AccessReq = struct {
        objectKey: []const u8,
        expirySeconds: u32 = 3600,
    };
    const req = ctx.bindJson(AccessReq) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    const url = third_mod.accessUrl(core.getAllocator(), req.objectKey, req.expirySeconds) catch |err| {
        return sendFail(ctx, core.ErrorCode.object_access_url, @errorName(err));
    };
    defer core.getAllocator().free(url);
    return sendOk(ctx, .{ .url = url });
}

pub fn handleObjectAuthSign(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const SignReq = struct {
        objectKey: []const u8,
        method: []const u8 = "GET",
        expirySeconds: u32 = 3600,
        // Multipart part signing: when both are present the URL is a
        // presigned part PUT (canonical query carries uploadId +
        // partNumber); without them this is the single-object presign.
        uploadID: ?[]const u8 = null,
        partNumber: ?i32 = null,
    };
    const req = ctx.bindJson(SignReq) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    const url = if (req.uploadID != null or req.partNumber != null) blk: {
        const upload_id = req.uploadID orelse return sendFail(ctx, 400, "uploadID required with partNumber");
        const part_number = req.partNumber orelse return sendFail(ctx, 400, "partNumber required with uploadID");
        if (!std.mem.eql(u8, req.method, "PUT")) return sendFail(ctx, 400, "multipart part signing requires PUT");
        break :blk third_mod.presignedPartUrl(core.getAllocator(), req.objectKey, upload_id, part_number, req.expirySeconds) catch |err| {
            return sendFail(ctx, core.ErrorCode.object_auth_sign, @errorName(err));
        };
    } else third_mod.presignedUrl(core.getAllocator(), req.method, req.objectKey, req.expirySeconds) catch |err| {
        return sendFail(ctx, core.ErrorCode.object_auth_sign, @errorName(err));
    };
    defer core.getAllocator().free(url);
    return sendOk(ctx, .{ .url = url });
}

pub fn handleObjectPartLimit(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    return sendOk(ctx, .{ .minPartSize = 1024 * 1024, .maxPartSize = 100 * 1024 * 1024, .maxNumSize = 10000 });
}

pub fn handleObjectPartSize(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const SizeReq = struct {
        size: ?i64 = null,
        fileSize: ?i64 = null,
    };
    const req = ctx.bindJson(SizeReq) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    const file_size = req.size orelse req.fileSize orelse 0;
    return sendOk(ctx, .{ .partSize = third_mod.calcPartSize(file_size) });
}

pub fn handleInitiateMultipartUpload(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const InitReq = struct {
        objectKey: []const u8,
    };
    const req = ctx.bindJson(InitReq) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    const upload_id = third_mod.initiateMultipartUpload(core.getAllocator(), req.objectKey) catch |err| {
        return sendFail(ctx, core.ErrorCode.object_initiate_multipart, @errorName(err));
    };
    defer core.getAllocator().free(upload_id);
    return sendOk(ctx, .{ .uploadID = upload_id });
}

pub fn handleCompleteMultipartUpload(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const Part = struct {
        partNumber: i32,
        eTag: []const u8,
    };
    const CompleteReq = struct {
        objectKey: []const u8,
        uploadID: []const u8,
        parts: []const Part,
    };
    const req = ctx.bindJson(CompleteReq) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    if (req.parts.len == 0) return sendFail(ctx, 400, "parts required");

    const allocator = ctx.arenaAlloc();
    const parts = allocator.alloc(third_mod.PartETag, req.parts.len) catch {
        return sendFail(ctx, core.ErrorCode.object_complete_multipart, "OutOfMemory");
    };
    for (req.parts, 0..) |p, i| {
        parts[i] = .{ .part_number = p.partNumber, .e_tag = p.eTag };
    }
    third_mod.completeMultipartUpload(core.getAllocator(), req.objectKey, req.uploadID, parts) catch |err| {
        return sendFail(ctx, core.ErrorCode.object_complete_multipart, @errorName(err));
    };
    return sendOk(ctx, .{});
}

pub fn handleAbortMultipartUpload(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const AbortReq = struct {
        objectKey: []const u8,
        uploadID: []const u8,
    };
    const req = ctx.bindJson(AbortReq) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    third_mod.abortMultipartUpload(core.getAllocator(), req.objectKey, req.uploadID) catch |err| {
        return sendFail(ctx, core.ErrorCode.object_abort_multipart, @errorName(err));
    };
    return sendOk(ctx, .{});
}

pub fn handleSearchLogs(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const Page = struct {
        pageNumber: i32 = 1,
        showNumber: i32 = 20,
    };
    const SearchReq = struct {
        userID: ?[]const u8 = null,
        // open-im-chat admin panel sends `keyword` (user ID search box).
        keyword: ?[]const u8 = null,
        platform: ?i32 = null,
        startTime: ?i64 = null,
        endTime: ?i64 = null,
        pageNumber: ?i32 = null,
        showNumber: ?i32 = null,
        pagination: ?Page = null,
    };
    const req = ctx.bindJson(SearchReq) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    const user_filter = req.userID orelse req.keyword;
    const page_number: i32 = if (req.pagination) |p| p.pageNumber else (req.pageNumber orelse 1);
    const show_number: i32 = if (req.pagination) |p| p.showNumber else (req.showNumber orelse 20);
    // Clients may send epoch milliseconds (JS Date.getTime); DB filters use seconds.
    const start_time = toEpochSeconds(req.startTime);
    const end_time = toEpochSeconds(req.endTime);
    const result = third_mod.searchLogs(core.getAllocator(), user_filter, req.platform, start_time, end_time, page_number, show_number) catch |err| {
        return sendFail(ctx, core.ErrorCode.search_logs, @errorName(err));
    };
    var logs_json = std.ArrayList(@TypeOf(dto.logEntryToJson(result.logs[0]))).empty;
    defer logs_json.deinit(core.getAllocator());
    for (result.logs) |l| {
        try logs_json.append(core.getAllocator(), dto.logEntryToJson(l));
    }

    // open-im-chat admin contract: `logsInfos` (camelCase logID/url/filename).
    const AdminLogView = struct {
        logID: []const u8,
        userID: []const u8,
        nickname: []const u8,
        platform: i32,
        url: []const u8,
        filename: []const u8,
        createTime: i64,
        systemType: []const u8,
        version: []const u8,
        ex: []const u8,
    };
    var admin_logs = std.ArrayList(AdminLogView).empty;
    defer admin_logs.deinit(core.getAllocator());
    for (result.logs) |l| {
        const log_id = try std.fmt.allocPrint(core.getAllocator(), "{d}", .{l.id});
        const filename = if (std.mem.lastIndexOfScalar(u8, l.file_url, '/')) |slash|
            l.file_url[slash + 1 ..]
        else
            l.file_url;
        const user = user_mod.getUser(l.user_id) catch null;
        try admin_logs.append(core.getAllocator(), .{
            .logID = log_id,
            .userID = l.user_id,
            .nickname = if (user) |u| u.nickname else "",
            .platform = l.platform,
            .url = l.file_url,
            .filename = filename,
            .createTime = l.created_at,
            .systemType = "",
            .version = "",
            .ex = "",
        });
    }
    return sendOk(ctx, .{ .logs = logs_json.items, .logsInfos = admin_logs.items, .total = result.total });
}

pub fn handleSetAppBadge(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const BadgeReq = struct {
        userID: []const u8,
        appUnreadCount: i32,
    };
    const req = ctx.bindJson(BadgeReq) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    core.logInfo("Set app badge user={s} count={d}", .{ req.userID, req.appUnreadCount });
    return sendOk(ctx, .{ .unreadCount = req.appUnreadCount });
}

pub fn handleUploadLogs(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const LogReq = struct {
        userID: []const u8,
        platform: i32,
        fileURL: []const u8,
    };
    const req = ctx.bindJson(LogReq) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    third_mod.saveLog(req.userID, req.platform, req.fileURL) catch |err| {
        return sendFail(ctx, core.ErrorCode.upload_logs, @errorName(err));
    };
    return sendOk(ctx, null);
}
