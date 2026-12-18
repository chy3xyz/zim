// Domain handlers: self-hosted bot agents (Phase 121).
// Routes: POST /agent/create | /agent/delete | /agent/update | /agent/page
// (registered in ../handlers.zig `admin_routes`). Auth: unified admin token
// (helpers.requireAdminCaller) — no X-Admin-Secret header required.

const std = @import("std");
const core = @import("core");
const zmodu = @import("zmodu");
const http = zmodu.http;
const bot_mod = @import("../../bot.zig");
const admin_mod = @import("../../admin.zig");
const user_mod = @import("../../user.zig");
const user_model = @import("../../user/model.zig");
const GatewayRoutes = @import("../handlers.zig").GatewayRoutes;
const helpers = @import("helpers.zig");
const sendOk = helpers.sendOk;
const sendFail = helpers.sendFail;

fn strField(obj: std.json.ObjectMap, key: []const u8) ?[]const u8 {
    const v = obj.get(key) orelse return null;
    return if (v == .string) v.string else null;
}

fn intField(obj: std.json.ObjectMap, key: []const u8) ?i64 {
    const v = obj.get(key) orelse return null;
    return switch (v) {
        .integer => |i| i,
        .float => |f| @intFromFloat(f),
        else => null,
    };
}

const BotAgentView = struct {
    userID: []const u8,
    nickname: []const u8,
    faceURL: []const u8,
    url: []const u8,
    identity: []const u8,
    model: []const u8,
    prompts: []const u8,
    createTime: i64,
    key: []const u8 = "",
    hasKey: bool,
};

fn genAgentId(allocator: std.mem.Allocator) ![]const u8 {
    for (0..16) |_| {
        var bytes: [10]u8 = undefined;
        core.secureRandomBytes(&bytes);
        var buf: [14]u8 = undefined;
        @memcpy(buf[0..4], bot_mod.agent_prefix);
        for (bytes, 0..) |b, i| buf[4 + i] = '0' + (b % 10);
        if (!bot_mod.persistence.agentExists(&buf) and !admin_mod.persistence.userExists(&buf)) {
            return try allocator.dupe(u8, &buf);
        }
    }
    return error.AgentIdGenerationFailed;
}

pub fn handleBotCreate(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    if (helpers.requireAdminCaller(ctx) == null) return sendFail(ctx, core.ErrorCode.unauthorized, "admin required");
    const arena = ctx.arenaAlloc();
    const body = ctx.body orelse return sendFail(ctx, 400, "empty body");
    const parsed = std.json.parseFromSlice(std.json.Value, arena, body, .{}) catch |err| return sendFail(ctx, 400, @errorName(err));
    if (parsed.value != .object) return sendFail(ctx, 400, "object body required");
    const root = parsed.value.object;
    const obj = if (root.get("agent")) |a| blk: {
        if (a != .object) return sendFail(ctx, 400, "agent must be an object");
        break :blk a.object;
    } else root;

    const nickname = strField(obj, "nickname") orelse "";
    if (nickname.len == 0) return sendFail(ctx, 400, "nickname required");
    const face_url = strField(obj, "faceURL") orelse strField(obj, "faceUrl") orelse "";
    const url = strField(obj, "url") orelse "";
    const key = strField(obj, "key") orelse strField(obj, "apiKey") orelse "";
    const identity = strField(obj, "identity") orelse "";
    const model = strField(obj, "model") orelse "";
    const prompts = strField(obj, "prompts") orelse "";

    var agent_id: []const u8 = undefined;
    if (strField(obj, "userID")) |raw| {
        if (raw.len == 0) {
            agent_id = try genAgentId(arena);
        } else if (std.mem.startsWith(u8, raw, bot_mod.agent_prefix)) {
            agent_id = raw;
        } else {
            agent_id = try std.fmt.allocPrint(arena, "{s}{s}", .{ bot_mod.agent_prefix, raw });
        }
    } else {
        agent_id = try genAgentId(arena);
    }
    if (bot_mod.persistence.agentExists(agent_id) or admin_mod.persistence.userExists(agent_id)) {
        return sendFail(ctx, core.ErrorCode.bot_error, "agent userID already exists");
    }

    _ = user_mod.createUser(.{
        .user_id = agent_id,
        .nickname = nickname,
        .face_url = face_url,
        .gender = 1,
        .app_manager_level = user_model.APP_MANAGER_ROBOT,
    }) catch |err| {
        return sendFail(ctx, core.ErrorCode.bot_error, @errorName(err));
    };

    bot_mod.persistence.createAgent(.{
        .user_id = agent_id,
        .nickname = nickname,
        .face_url = face_url,
        .url = url,
        .api_key = key,
        .identity = identity,
        .model = model,
        .prompts = prompts,
    }) catch |err| {
        _ = user_mod.deleteUser(agent_id);
        return sendFail(ctx, core.ErrorCode.bot_error, @errorName(err));
    };
    admin_mod.persistence.addNotificationAccount(agent_id, nickname, face_url) catch {};
    core.logJson(.{ .event = "bot_agent_created", .module = "bot", .agent = agent_id });
    return sendOk(ctx, .{ .userID = agent_id });
}

pub fn handleBotUpdate(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    if (helpers.requireAdminCaller(ctx) == null) return sendFail(ctx, core.ErrorCode.unauthorized, "admin required");
    const arena = ctx.arenaAlloc();
    const body = ctx.body orelse return sendFail(ctx, 400, "empty body");
    const parsed = std.json.parseFromSlice(std.json.Value, arena, body, .{}) catch |err| return sendFail(ctx, 400, @errorName(err));
    if (parsed.value != .object) return sendFail(ctx, 400, "object body required");
    const root = parsed.value.object;
    const obj = if (root.get("agent")) |a| blk: {
        if (a != .object) return sendFail(ctx, 400, "agent must be an object");
        break :blk a.object;
    } else root;
    const user_id = strField(obj, "userID") orelse strField(root, "userID") orelse return sendFail(ctx, 400, "userID required");

    const new_nickname = strField(obj, "nickname");
    const new_face = strField(obj, "faceURL") orelse strField(obj, "faceUrl");
    const new_url = strField(obj, "url");
    const new_key = strField(obj, "key") orelse strField(obj, "apiKey");
    const new_identity = strField(obj, "identity");
    const new_model = strField(obj, "model");
    const new_prompts = strField(obj, "prompts");

    const updated = bot_mod.persistence.updateAgent(user_id, .{
        .nickname = new_nickname,
        .face_url = new_face,
        .url = new_url,
        .api_key = new_key,
        .identity = new_identity,
        .model = new_model,
        .prompts = new_prompts,
    }) catch |err| return sendFail(ctx, core.ErrorCode.bot_error, @errorName(err));
    if (!updated) return sendFail(ctx, 404, "agent not found");

    if (new_nickname != null or new_face != null) {
        _ = user_mod.updateUser(user_id, .{ .nickname = new_nickname, .face_url = new_face }) catch {};
        _ = admin_mod.persistence.updateNotificationAccount(user_id, new_nickname, new_face) catch false;
    }
    core.logJson(.{ .event = "bot_agent_updated", .module = "bot", .agent = user_id });
    return sendOk(ctx, null);
}

pub fn handleBotDelete(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    if (helpers.requireAdminCaller(ctx) == null) return sendFail(ctx, core.ErrorCode.unauthorized, "admin required");
    const arena = ctx.arenaAlloc();
    const body = ctx.body orelse return sendFail(ctx, 400, "empty body");
    const parsed = std.json.parseFromSlice(std.json.Value, arena, body, .{}) catch |err| return sendFail(ctx, 400, @errorName(err));
    if (parsed.value != .object) return sendFail(ctx, 400, "object body required");
    const root = parsed.value.object;

    var ids = std.ArrayList([]const u8).empty;
    defer ids.deinit(arena);
    if (root.get("userIDs")) |v| {
        if (v == .array) {
            for (v.array.items) |item| {
                if (item == .string) try ids.append(arena, item.string);
            }
        }
    }
    if (strField(root, "userID")) |single| try ids.append(arena, single);
    if (ids.items.len == 0) return sendFail(ctx, 400, "userIDs required");

    var removed: i64 = 0;
    for (ids.items) |uid| {
        if (!bot_mod.persistence.agentExists(uid)) continue;
        bot_mod.persistence.deleteAgents(&.{uid}) catch |err| {
            return sendFail(ctx, core.ErrorCode.bot_error, @errorName(err));
        };
        admin_mod.persistence.removeNotificationAccount(uid) catch {};
        _ = user_mod.deleteUser(uid);
        removed += 1;
    }
    core.logJson(.{ .event = "bot_agent_deleted", .module = "bot", .count = removed });
    return sendOk(ctx, .{ .deleted = removed });
}

pub fn handleBotPage(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    if (helpers.requireAdminCaller(ctx) == null) return sendFail(ctx, core.ErrorCode.unauthorized, "admin required");
    const arena = ctx.arenaAlloc();
    var parsed_opt: ?std.json.Value = null;
    if (ctx.body) |body| {
        const trimmed = std.mem.trim(u8, body, " \t\r\n");
        if (trimmed.len > 0) {
            const parsed = std.json.parseFromSlice(std.json.Value, arena, body, .{}) catch |err| return sendFail(ctx, 400, @errorName(err));
            if (parsed.value != .object) return sendFail(ctx, 400, "object body required");
            parsed_opt = parsed.value;
        }
    }

    var page_number: i64 = 1;
    var show_number: i64 = 20;
    var filter = std.ArrayList([]const u8).empty;
    defer filter.deinit(arena);
    if (parsed_opt) |val| {
        const root = val.object;
        if (root.get("pagination")) |p| {
            if (p == .object) {
                if (intField(p.object, "pageNumber")) |n| page_number = n;
                if (intField(p.object, "showNumber")) |n| show_number = n;
            }
        }
        if (intField(root, "pageNumber")) |n| page_number = n;
        if (intField(root, "showNumber")) |n| show_number = n;
        if (root.get("userIDs")) |v| {
            if (v == .array) {
                for (v.array.items) |item| {
                    if (item == .string) try filter.append(arena, item.string);
                }
            }
        }
    }
    if (page_number < 1) page_number = 1;
    if (show_number < 1) show_number = 20;
    if (show_number > 200) show_number = 200;
    const offset = (page_number - 1) * show_number;

    const rows = bot_mod.persistence.listAgents(arena, filter.items, offset, show_number) catch |err| {
        return sendFail(ctx, core.ErrorCode.db_error, @errorName(err));
    };
    const total = bot_mod.persistence.countAgents(arena, filter.items);
    var views = std.ArrayList(BotAgentView).empty;
    defer views.deinit(arena);
    for (rows) |r| {
        try views.append(arena, .{
            .userID = r.user_id,
            .nickname = r.nickname,
            .faceURL = r.face_url,
            .url = r.url,
            .identity = r.identity,
            .model = r.model,
            .prompts = r.prompts,
            .createTime = r.create_time * 1000,
            .hasKey = r.api_key.len > 0,
        });
    }
    return sendOk(ctx, .{ .total = total, .agents = views.items });
}
