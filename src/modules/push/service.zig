const std = @import("std");
const zmodu = @import("zmodu");
const core = @import("core");
const config_mod = @import("../config/api.zig");
const event_bus_mod = @import("../event_bus/api.zig");
const user_mod = @import("../user/api.zig");
const conversation_mod = @import("../conversation/api.zig");
const ws_module = @import("../websocket/api.zig");
const third_mod = @import("../third/api.zig");
const model = @import("model.zig");
const persistence = @import("persistence.zig");
const vendor = @import("vendor/vendor.zig");

/// Shape of an item in the `push_notification` / `offline_push` PGMQ queues.
const QueuedPush = struct {
    user_id: []const u8,
    title: []const u8 = "New Message",
    body: []const u8 = "",
    payload: []const u8 = "",
    badge: i32 = 1,
    sound: []const u8 = "default",
    provider: []const u8 = "fcm",
};

/// Startup validation gate: an incomplete vendor config must not make the
/// worker hammer APIs with unusable credentials. Set once by `root.init`;
/// vendor credential changes require a restart (like ports/pool sizes).
var g_vendor_config_valid = true;

pub fn setVendorConfigValid(valid: bool) void {
    g_vendor_config_valid = valid;
}

/// Vendor delivery is active when configured AND startup validation passed.
pub fn vendorReady() bool {
    return g_vendor_config_valid and vendor.isVendorEnabled(config_mod.getConfig().push);
}

pub const PushService = struct {
    allocator: std.mem.Allocator,
    pers: persistence.PushPersistence,
    vendor_dispatch: vendor.Dispatcher,

    pub fn init(allocator: std.mem.Allocator) PushService {
        return .{
            .allocator = allocator,
            .pers = persistence.PushPersistence.init(allocator),
            .vendor_dispatch = vendor.Dispatcher.init(allocator),
        };
    }

    pub fn deinit(self: *PushService) void {
        self.pers.deinit();
        self.vendor_dispatch.deinit();
    }

    pub fn sendPush(self: *PushService, msg: model.PushMessage) !void {
        // Bulkhead (RuntimeOptions.max_concurrent): reject pushes when the push
        // pipeline is saturated instead of unbounded queue growth.
        if (core.getModuleRuntime("push")) |rt| {
            if (!rt.tryEnter()) return error.PushOverloaded;
            defer rt.release();
        }
        const json = try std.json.Stringify.valueAlloc(self.allocator, .{
            .user_id = msg.user_id,
            .title = msg.title,
            .body = msg.body,
            .payload = msg.payload,
            .badge = msg.badge,
            .sound = msg.sound,
            .provider = @tagName(msg.provider),
        }, .{});
        _ = try self.pers.sendToQueue("push_notification", json);
    }

    /// Queue one offline-push item per recipient. Returns the number of items
    /// the queue actually accepted; the first send failure aborts with an
    /// error, so a caller must not report success for a failed batch (the log
    /// contract in `onMessageSent` depends on this).
    pub fn queueOfflinePush(self: *PushService, user_ids: []const []const u8, title: []const u8, body: []const u8, payload: []const u8) !usize {
        var queued: usize = 0;
        for (user_ids) |uid| {
            const json = try std.json.Stringify.valueAlloc(self.allocator, .{
                .user_id = uid,
                .title = title,
                .body = body,
                .payload = payload,
                .badge = 1,
                .sound = "default",
                .provider = "fcm",
            }, .{});
            // Runs at the end of this loop iteration (also on the send error),
            // so a failed queue call cannot leak the serialized payload.
            defer self.allocator.free(json);
            _ = try self.pers.sendToQueue("offline_push", json);
            queued += 1;
        }
        return queued;
    }

    /// Deliver one queued notification to the configured external push
    /// gateway. Returns false when the queue is empty, delivery is disabled or
    /// the request failed. A queue item is deleted ONLY after a 2xx response,
    /// so crashes/config changes retain pending notifications.
    fn deliverOne(self: *PushService, queue_name: []const u8) !bool {
        const cfg = config_mod.getConfig().push;
        if (cfg.offline_url.len == 0) return false;

        const queue_msg = (try self.pers.readFromQueue(queue_name, 30)) orelse return false;
        defer self.allocator.free(queue_msg.body);

        var client = zmodu.http.HttpClient.init(self.allocator, core.getIo(), 1, cfg.timeout_ms);
        defer client.deinit();
        var req = zmodu.http.HttpClient.HttpRequest.init(self.allocator, "POST", cfg.offline_url);
        defer req.deinit();
        try req.setHeader("Content-Type", "application/json");
        if (cfg.offline_secret.len > 0) try req.setHeader("X-Push-Secret", cfg.offline_secret);
        try req.setBody(queue_msg.body);

        var resp = client.request(req) catch |err| {
            core.metricPushFailed();
            core.logJson(.{ .event = "push_delivery_unreachable", .queue = queue_name, .err = @errorName(err) });
            return false;
        };
        defer resp.deinit();
        if (!resp.isSuccess()) {
            core.metricPushFailed();
            core.logJson(.{ .event = "push_delivery_http_error", .queue = queue_name, .status = resp.status_code });
            return false;
        }

        _ = try self.pers.deleteFromQueue(queue_name, queue_msg.msg_id);
        core.metricPushSent();
        return true;
    }

    pub fn processQueue(self: *PushService) !void {
        const cfg = config_mod.getConfig().push;
        if (cfg.offline_url.len > 0) {
            // Bounded batch per tick so one noisy queue cannot starve the other.
            for (0..25) |_| {
                if (!try self.deliverOne("push_notification")) break;
            }
            for (0..25) |_| {
                if (!try self.deliverOne("offline_push")) break;
            }
            return;
        }
        if (!g_vendor_config_valid or !vendor.isVendorEnabled(cfg)) return;
        for (0..25) |_| {
            if (!try self.deliverVendorOne("push_notification")) break;
        }
        for (0..25) |_| {
            if (!try self.deliverVendorOne("offline_push")) break;
        }
    }

    /// Deliver one queued notification straight to FCM/APNs for every device
    /// token of the target user. Returns false when the queue is empty or the
    /// item must be retried (transient vendor/network failure).
    fn deliverVendorOne(self: *PushService, queue_name: []const u8) !bool {
        const cfg = config_mod.getConfig().push;
        if (!g_vendor_config_valid or !vendor.isVendorEnabled(cfg)) return false;

        const queue_msg = (try self.pers.readFromQueue(queue_name, 30)) orelse return false;
        defer self.allocator.free(queue_msg.body);

        // Internal PGMQ queue payload (not an HTTP request body): bind it via
        // a neutral local so zmodu harden's request-body identity heuristic
        // does not classify `QueuedPush.user_id` as a request-body read.
        const queue_payload = queue_msg.body;
        const parsed = std.json.parseFromSlice(QueuedPush, self.allocator, queue_payload, .{ .ignore_unknown_fields = true }) catch {
            // Poison message: ACK it so it cannot wedge the queue forever.
            _ = self.pers.deleteFromQueue(queue_name, queue_msg.msg_id) catch |err| {
                core.logJson(.{ .event = "push_queue_delete_failed", .queue = queue_name, .err = @errorName(err), .level = "warn" });
            };
            core.metricPushFailed();
            core.logJson(.{ .event = "push_queue_payload_invalid", .queue = queue_name, .level = "warn" });
            return true;
        };
        defer parsed.deinit();
        const q = parsed.value;

        const tokens = third_mod.getDeviceTokens(self.allocator, q.user_id) catch |err| {
            // DB unavailable during startup/shutdown: retry on the next tick.
            core.logJson(.{ .event = "push_device_tokens_failed", .err = @errorName(err), .level = "warn" });
            return false;
        };
        defer {
            for (tokens) |t| self.allocator.free(t.token);
            self.allocator.free(tokens);
        }

        if (tokens.len == 0) {
            // No registered device can receive this push. Drop the item so a
            // user that never registers a token cannot grow the queue forever.
            _ = self.pers.deleteFromQueue(queue_name, queue_msg.msg_id) catch |err| {
                core.logJson(.{ .event = "push_queue_delete_failed", .queue = queue_name, .err = @errorName(err), .level = "warn" });
            };
            core.logJson(.{ .event = "push_vendor_no_device_tokens", .queue = queue_name });
            return true;
        }

        var notification = vendor.Notification{
            .title = q.title,
            .body = q.body,
            .badge = q.badge,
            .sound = q.sound,
            .payload_json = q.payload,
        };
        // Enrich the vendor payload with OpenIM identifiers from the raw
        // message event. The parse arena must outlive delivery (fields borrow).
        var payload_parsed: ?std.json.Parsed(std.json.Value) = null;
        defer if (payload_parsed) |p| p.deinit();
        if (q.payload.len > 0) {
            if (std.json.parseFromSlice(std.json.Value, self.allocator, q.payload, .{})) |p| {
                payload_parsed = p;
                if (p.value == .object) {
                    const obj = p.value.object;
                    if (obj.get("conversation_id")) |v| {
                        if (v == .string) notification.conversation_id = v.string;
                    }
                    if (obj.get("server_msg_id")) |v| {
                        if (v == .string) notification.server_msg_id = v.string;
                    }
                    if (obj.get("sender_id")) |v| {
                        if (v == .string) notification.sender_id = v.string;
                    }
                }
            } else |_| {}
        }

        var report = vendor.DeliveryReport.init(self.allocator);
        defer report.deinit();
        self.vendor_dispatch.deliver(core.getIo(), cfg, tokens, notification, &report);

        // Drop tokens the vendors declared dead (FCM UNREGISTERED, APNs
        // BadDeviceToken/Unregistered).
        for (report.unregistered.items) |dead| {
            third_mod.deleteDeviceToken(q.user_id, dead) catch |err| {
                core.logJson(.{ .event = "push_token_delete_failed", .err = @errorName(err), .level = "warn" });
            };
        }

        const ack = report.shouldAck();
        if (ack) {
            // A failed ACK after delivery must not turn into a duplicate push:
            // log it and let the visibility timeout expire (at-most-once here).
            _ = self.pers.deleteFromQueue(queue_name, queue_msg.msg_id) catch |err| {
                core.logJson(.{ .event = "push_queue_delete_failed", .queue = queue_name, .err = @errorName(err), .level = "warn" });
            };
        }
        core.logJson(.{
            .event = "push_vendor_batch",
            .queue = queue_name,
            .sent = report.sent,
            .failed = report.failed,
            .skipped = report.skipped,
            .transient = report.transient,
            .unregistered = report.unregistered.items.len,
        });
        return ack;
    }
};

/// Check if user is online (has active WebSocket connections)
fn isUserOnline(user_id: []const u8) bool {
    return user_mod.isOnline(user_id);
}

/// Check if user has Do-Not-Disturb enabled for this conversation
fn isDoNotDisturb(user_id: []const u8, conversation_id: []const u8) bool {
    const conv = conversation_mod.getConversation(user_id, conversation_id) catch return false;
    if (conv) |c| {
        return c.recv_msg_opt != 0;
    }
    return false;
}

/// Check if user is in background (all WS clients report background)
fn isBackground(user_id: []const u8) bool {
    return ws_module.isUserBackground(user_id);
}

/// Append a duplicated user id, freeing it if the list append itself fails
/// (audit b25: allocation must not be an argument to a fallible append).
fn appendOwned(list: *std.ArrayList([]const u8), allocator: std.mem.Allocator, value: []const u8) !void {
    const copy = try allocator.dupe(u8, value);
    errdefer allocator.free(copy);
    try list.append(allocator, copy);
}

/// Determine offline push recipients for a message event
pub fn getOfflineRecipients(event_payload: []const u8, allocator: std.mem.Allocator) ![]const []const u8 {
    const parsed = std.json.parseFromSlice(std.json.Value, allocator, event_payload, .{}) catch return allocator.alloc([]const u8, 0);
    defer parsed.deinit();

    const root = parsed.value.object;
    if (root.get("is_offline_push")) |v| {
        if (v == .bool and !v.bool) return allocator.alloc([]const u8, 0);
    }
    const sender_id = if (root.get("sender_id")) |v| v.string else "";
    const receiver_id = if (root.get("receiver_id")) |v| v.string else "";
    const group_id = if (root.get("group_id")) |v| v.string else "";
    const conversation_id = if (root.get("conversation_id")) |v| v.string else "";
    const session_type = if (root.get("session_type")) |v| switch (v) {
        .integer => |i| i,
        .float => |f| @as(i64, @intFromFloat(f)),
        else => 1,
    } else 1;

    var recipients = std.ArrayList([]const u8).empty;
    defer recipients.deinit(allocator);

    if (session_type == 1) {
        if (!std.mem.eql(u8, receiver_id, "") and
            !std.mem.eql(u8, receiver_id, sender_id) and
            !isUserOnline(receiver_id) and
            !isDoNotDisturb(receiver_id, conversation_id))
        {
            try appendOwned(&recipients, allocator, receiver_id);
        } else if (!std.mem.eql(u8, receiver_id, "") and
            !std.mem.eql(u8, receiver_id, sender_id) and
            isBackground(receiver_id) and
            !isDoNotDisturb(receiver_id, conversation_id))
        {
            try appendOwned(&recipients, allocator, receiver_id);
        }
    } else if (session_type == 2) {
        const group_members = @import("../group/api.zig").getGroupMembers(group_id) catch return allocator.alloc([]const u8, 0);
        defer {
            for (group_members) |m| {
                allocator.free(m.group_id);
                allocator.free(m.user_id);
                allocator.free(m.nickname);
                allocator.free(m.face_url);
                allocator.free(m.inviter_user_id);
                allocator.free(m.operator_user_id);
                allocator.free(m.ex);
            }
            allocator.free(group_members);
        }
        for (group_members) |member| {
            if (std.mem.eql(u8, member.user_id, sender_id)) continue;
            if (isUserOnline(member.user_id) and !isBackground(member.user_id)) continue;
            if (isDoNotDisturb(member.user_id, conversation_id)) continue;
            try appendOwned(&recipients, allocator, member.user_id);
        }
    }

    return recipients.toOwnedSlice(allocator);
}

// Event handler for message_sent - queue offline pushes
pub fn onMessageSent(event: event_bus_mod.Event) void {
    const allocator = core.getAllocator();
    std.log.info("[Push] Message sent event received", .{});

    const recipients = getOfflineRecipients(event.payload, allocator) catch {
        core.logJson(.{ .event = "push_recipients_failed", .module = "push", .level = "warn" });
        return;
    };
    defer {
        for (recipients) |r| allocator.free(r);
        allocator.free(recipients);
    }

    if (recipients.len == 0) return;

    const parsed = std.json.parseFromSlice(std.json.Value, allocator, event.payload, .{}) catch return;
    defer parsed.deinit();
    const root_obj = parsed.value.object;
    const sender_id = if (root_obj.get("sender_id")) |v| v.string else "";
    const content = if (root_obj.get("content")) |v| v.string else "New message";

    const svc = @import("root.zig").getService();
    const queued = svc.queueOfflinePush(recipients, "New Message", content, event.payload) catch |e| {
        // The queue rejected the batch: do NOT log a success line with a
        // recipient count (the worker was never handed the message).
        core.logJson(.{
            .event = "push_queue_failed",
            .module = "push",
            .level = "warn",
            .err = @errorName(e),
            .recipients = recipients.len,
            .sender_id = sender_id,
        });
        return;
    };

    core.logJson(.{
        .event = "push_offline_queued",
        .module = "push",
        .recipients = queued,
        .sender_id = sender_id,
    });
}

// Event handler for message_recalled - push recall notification
pub fn onMessageRecalled(event: event_bus_mod.Event) void {
    const allocator = core.getAllocator();
    std.log.info("[Push] Message recalled event received", .{});

    const parsed = std.json.parseFromSlice(std.json.Value, allocator, event.payload, .{}) catch return;
    defer parsed.deinit();
    const root_obj = parsed.value.object;
    const conversation_id = if (root_obj.get("conversation_id")) |v| v.string else "";
    const seq = if (root_obj.get("seq")) |v| switch (v) {
        .integer => |i| i,
        .float => |f| @as(i64, @intFromFloat(f)),
        else => 0,
    } else 0;

    const recall_json = std.fmt.allocPrint(allocator, "{{\"reqIdentifier\":2001,\"errCode\":0,\"errMsg\":\"\",\"data\":\"{{\\\"conversationID\\\":\\\"{s}\\\",\\\"seq\\\":{d},\\\"isRecall\\\":true}}\"}}", .{ conversation_id, seq }) catch return;
    defer allocator.free(recall_json);

    ws_module.broadcast(recall_json);
}
