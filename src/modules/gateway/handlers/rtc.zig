// Domain handlers split from gateway/handlers.zig.
// Handler bodies are verbatim copies; routes live in ../handlers.zig.
// File: rtc.zig
//
// Phase 84: meeting/participant state moved from in-memory maps to
// PostgreSQL (gateway/rtc_persistence.zig) — rooms survive restarts and
// stale rooms are archived at gateway start. Handler contracts (request /
// response shapes) are unchanged. Error policy: persistence failures surface
// as 500s; "room/participant unknown" stays a 200 no-op like the legacy
// maps, except create which now reports a duplicate room as 409.

const std = @import("std");
const core = @import("core");
const zmodu = @import("zmodu");
const http = zmodu.http;
const ws_module = @import("../../websocket.zig");
const config_mod = @import("../../config.zig");
const sdkws = @import("sdkws");

const gw_root = @import("../root.zig");
const rtc_pers = @import("../rtc_persistence.zig");
const rtc_sfu = @import("../rtc_sfu.zig");
const GatewayRoutes = @import("../handlers.zig").GatewayRoutes;
const helpers = @import("helpers.zig");
const sendOk = helpers.sendOk;
const sendFail = helpers.sendFail;
const dto = @import("../dto.zig");

/// Max webhook body accepted from the SFU bridge (roster events are small).
const sfu_webhook_max_body = 64 * 1024;

pub fn handleRTCMeetingAccept(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const AcceptReq = struct {
        roomID: []const u8,
        userID: []const u8,
    };
    const req = ctx.bindJson(AcceptReq) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    _ = rtc_pers.addParticipant(req.roomID, req.userID) catch |err| {
        return sendFail(ctx, core.ErrorCode.rtc_base, @errorName(err));
    };
    return sendOk(ctx, null);
}

pub fn handleRTCMeetingClose(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const CloseReq = struct {
        roomID: []const u8,
        userID: []const u8,
    };
    const req = ctx.bindJson(CloseReq) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    // Host check happens inside the transaction; non-host closes are a
    // silent no-op exactly like the legacy map path.
    const closed = rtc_pers.closeMeeting(req.roomID, req.userID) catch |err| {
        return sendFail(ctx, core.ErrorCode.rtc_base, @errorName(err));
    };
    if (closed) {
        // Media plane teardown is best-effort: the meeting is already gone
        // for zim clients, and LiveKit also reaps idle rooms.
        var result = rtc_sfu.deleteRoom(core.getAllocator(), core.getIo(), config_mod.getConfig().rtc, req.roomID);
        defer result.deinit(core.getAllocator());
        switch (result) {
            .failed => |f| core.logJson(.{ .event = "rtc_sfu_delete_room_failed", .room = req.roomID, .err = f.text() }),
            else => {},
        }
    }
    return sendOk(ctx, null);
}

pub fn handleRTCMeetingCreate(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const CreateReq = struct {
        hostUserID: []const u8,
        meetingName: []const u8,
    };
    const req = ctx.bindJson(CreateReq) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    const room_id = gw_root.generateRoomID(core.getAllocator()) catch |err| {
        return sendFail(ctx, core.ErrorCode.rtc_meeting_create, @errorName(err));
    };
    rtc_pers.createMeeting(room_id, req.hostUserID, req.meetingName) catch |err| switch (err) {
        error.RoomExists => return sendFail(ctx, 409, "room already active"),
        else => return sendFail(ctx, core.ErrorCode.rtc_meeting_create, @errorName(err)),
    };
    // Best-effort SFU room creation: LiveKit auto-creates on first join, so a
    // failed call must not fail the meeting (the webhook/join path still works).
    var sfu_result = rtc_sfu.createRoom(core.getAllocator(), core.getIo(), config_mod.getConfig().rtc, room_id);
    defer sfu_result.deinit(core.getAllocator());
    switch (sfu_result) {
        .failed => |f| core.logJson(.{ .event = "rtc_sfu_create_room_failed", .room = room_id, .err = f.text() }),
        else => {},
    }
    return sendOk(ctx, .{ .roomID = room_id });
}

pub fn handleRTCMeetingInfo(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const InfoReq = struct {
        roomID: []const u8,
    };
    const req = ctx.bindJson(InfoReq) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    const meeting = rtc_pers.getMeeting(req.roomID) catch |err| {
        return sendFail(ctx, core.ErrorCode.rtc_base, @errorName(err));
    } orelse return sendFail(ctx, 404, "Not Found");
    // camelCase contract (Go rtc.proto MeetingInfo style) — Phase 85.
    return sendOk(ctx, dto.meetingToJson(meeting));
}

pub fn handleRTCMeetingInvite(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const InviteReq = struct {
        roomID: []const u8,
        userIDs: [][]const u8,
    };
    const req = ctx.bindJson(InviteReq) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    const msg = try std.fmt.allocPrint(core.getAllocator(), "{{\"event\":\"rtc_invite\",\"roomID\":\"{s}\"}}", .{req.roomID});
    defer core.getAllocator().free(msg);
    for (req.userIDs) |uid| {
        ws_module.pushToUser(uid, msg);
    }
    return sendOk(ctx, null);
}

pub fn handleRTCMeetingJoin(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const JoinReq = struct {
        roomID: []const u8,
        userID: []const u8,
    };
    const req = ctx.bindJson(JoinReq) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    const meeting = rtc_pers.getMeeting(req.roomID) catch null;
    var role: []const u8 = "participant";
    if (meeting) |m| {
        if (std.mem.eql(u8, m.host_user_id, req.userID)) role = "host";
    }
    _ = rtc_pers.addParticipant(req.roomID, req.userID) catch |err| {
        return sendFail(ctx, core.ErrorCode.rtc_base, @errorName(err));
    };

    const cfg = config_mod.getConfig().rtc;
    if (!rtc_sfu.isConfigured(cfg)) {
        if (rtc_sfu.isMisconfigured(cfg)) {
            return sendFail(ctx, 503, "SFU media plane is misconfigured (sfu_url requires api_key and api_secret)");
        }
        // Signalling-only deployment — keep the legacy ack, no media fields.
        return sendOk(ctx, null);
    }
    if (meeting == null) {
        // Unknown/ended room: keep the legacy 200 ack but never mint a media
        // token — otherwise a guessable room id becomes a free SFU room.
        return sendOk(ctx, null);
    }
    const access = rtc_sfu.sfuToken(core.getAllocator(), req.userID, req.roomID, role) catch |err| {
        return sendFail(ctx, 503, switch (err) {
            error.SfuNotConfigured => "SFU media plane is not configured",
            else => @errorName(err),
        });
    };
    // The response is serialized before the handler returns; freeing here is a
    // no-op under the request arena and keeps direct/test calls leak-free.
    defer access.deinit(core.getAllocator());
    return sendOk(ctx, .{
        .roomID = req.roomID,
        .sfuToken = access.token,
        .sfuUrl = access.sfu_url,
        .role = role,
    });
}

pub fn handleRTCMeetingKick(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const KickReq = struct {
        roomID: []const u8,
        userID: []const u8,
    };
    const req = ctx.bindJson(KickReq) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    rtc_pers.removeParticipant(req.roomID, req.userID) catch |err| {
        return sendFail(ctx, core.ErrorCode.rtc_base, @errorName(err));
    };
    return sendOk(ctx, null);
}

pub fn handleRTCMeetingLeave(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const LeaveReq = struct {
        roomID: []const u8,
        userID: []const u8,
    };
    const req = ctx.bindJson(LeaveReq) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    rtc_pers.removeParticipant(req.roomID, req.userID) catch |err| {
        return sendFail(ctx, core.ErrorCode.rtc_base, @errorName(err));
    };
    return sendOk(ctx, null);
}

pub fn handleRTCMeetingList(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const list = rtc_pers.listActiveMeetings() catch |err| {
        return sendFail(ctx, core.ErrorCode.rtc_base, @errorName(err));
    };
    var items = std.ArrayList(@TypeOf(dto.meetingToJson(undefined))).empty;
    defer items.deinit(core.getAllocator());
    for (list) |m| {
        items.append(core.getAllocator(), dto.meetingToJson(m)) catch {};
    }
    return sendOk(ctx, .{ .meetings = items.items });
}

pub fn handleRTCMeetingMute(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const MuteReq = struct {
        roomID: []const u8,
        userID: []const u8,
    };
    const req = ctx.bindJson(MuteReq) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    rtc_pers.setParticipantFlag(req.roomID, req.userID, "is_muted", true) catch |err| {
        return sendFail(ctx, core.ErrorCode.rtc_base, @errorName(err));
    };
    return sendOk(ctx, null);
}

pub fn handleRTCMeetingRecordStart(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const RecordReq = struct {
        roomID: []const u8,
    };
    const req = ctx.bindJson(RecordReq) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    const cfg = config_mod.getConfig().rtc;
    if (!rtc_sfu.isConfigured(cfg)) {
        if (rtc_sfu.isMisconfigured(cfg)) {
            return sendFail(ctx, 503, "SFU media plane is misconfigured (sfu_url requires api_key and api_secret)");
        }
        // No media plane: keep the legacy local record marker.
        const rec_id = std.fmt.allocPrint(core.getAllocator(), "rec_{s}", .{req.roomID}) catch |err| {
            return sendFail(ctx, core.ErrorCode.rtc_base, @errorName(err));
        };
        rtc_pers.setRecordId(req.roomID, rec_id) catch |err| {
            return sendFail(ctx, core.ErrorCode.rtc_base, @errorName(err));
        };
        return sendOk(ctx, null);
    }

    var result = rtc_sfu.startRecording(core.getAllocator(), core.getIo(), cfg, req.roomID);
    defer result.deinit(core.getAllocator());
    switch (result) {
        .ok => |egress_id| {
            rtc_pers.setRecordId(req.roomID, egress_id) catch |err| {
                return sendFail(ctx, core.ErrorCode.rtc_base, @errorName(err));
            };
            return sendOk(ctx, .{ .recordID = egress_id });
        },
        .skipped => return sendFail(ctx, 503, "SFU media plane is not configured"),
        .failed => |f| return sendFail(ctx, 503, f.text()),
    }
}

pub fn handleRTCMeetingRecordStop(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const RecordReq = struct {
        roomID: []const u8,
    };
    const req = ctx.bindJson(RecordReq) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    const meeting = rtc_pers.getMeeting(req.roomID) catch null;
    const record_id: ?[]const u8 = if (meeting) |m| m.record_id else null;
    const cfg = config_mod.getConfig().rtc;

    // `rec_*` ids are the legacy local marker (created while the media plane
    // was disabled) — there is no egress to stop for them.
    const sfu_egress: ?[]const u8 = if (record_id) |id|
        (if (!std.mem.startsWith(u8, id, "rec_")) id else null)
    else
        null;

    if (rtc_sfu.isConfigured(cfg)) {
        if (sfu_egress) |egress_id| {
            var result = rtc_sfu.stopRecording(core.getAllocator(), core.getIo(), cfg, egress_id);
            defer result.deinit(core.getAllocator());
            switch (result) {
                .failed => |f| return sendFail(ctx, 503, f.text()),
                .ok, .skipped => {},
            }
        }
    }

    rtc_pers.setRecordId(req.roomID, null) catch |err| {
        return sendFail(ctx, core.ErrorCode.rtc_base, @errorName(err));
    };
    return sendOk(ctx, null);
}

pub fn handleRTCMeetingReject(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const RejectReq = struct {
        roomID: []const u8,
        userID: []const u8,
    };
    const req = ctx.bindJson(RejectReq) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    const host = rtc_pers.getHostUserId(req.roomID) catch |err| {
        return sendFail(ctx, core.ErrorCode.rtc_base, @errorName(err));
    } orelse return sendOk(ctx, null);
    const msg = try std.fmt.allocPrint(core.getAllocator(), "{{\"event\":\"rtc_reject\",\"roomID\":\"{s}\",\"userID\":\"{s}\"}}", .{ req.roomID, req.userID });
    defer core.getAllocator().free(msg);
    ws_module.pushToUser(host, msg);
    return sendOk(ctx, null);
}

pub fn handleRTCMeetingSetLayout(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const LayoutReq = struct {
        roomID: []const u8,
        layout: i32,
    };
    const req = ctx.bindJson(LayoutReq) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    rtc_pers.setLayout(req.roomID, req.layout) catch |err| {
        return sendFail(ctx, core.ErrorCode.rtc_base, @errorName(err));
    };
    return sendOk(ctx, null);
}

pub fn handleRTCMeetingSignal(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const SignalReq = struct {
        roomID: []const u8,
        userID: []const u8,
        signal: []const u8,
    };
    const req = ctx.bindJson(SignalReq) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    const ids = rtc_pers.getParticipantIds(req.roomID) catch |err| {
        return sendFail(ctx, core.ErrorCode.rtc_base, @errorName(err));
    };
    const msg = try std.fmt.allocPrint(core.getAllocator(), "{{\"event\":\"rtc_signal\",\"roomID\":\"{s}\",\"fromUserID\":\"{s}\",\"signal\":\"{s}\"}}", .{ req.roomID, req.userID, req.signal });
    defer core.getAllocator().free(msg);
    for (ids) |uid| {
        if (!std.mem.eql(u8, uid, req.userID)) {
            ws_module.pushToUser(uid, msg);
        }
    }
    return sendOk(ctx, null);
}

pub fn handleRTCMeetingTransferHost(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const TransferReq = struct {
        roomID: []const u8,
        oldHostUserID: []const u8,
        newHostUserID: []const u8,
    };
    const req = ctx.bindJson(TransferReq) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    // Ownership is checked in SQL (host_user_id = old). The legacy in-memory
    // path assigned the request-arena string into the global map — a
    // use-after-free once the request ended; persistence removes that class.
    _ = rtc_pers.transferHost(req.roomID, req.oldHostUserID, req.newHostUserID) catch |err| {
        return sendFail(ctx, core.ErrorCode.rtc_base, @errorName(err));
    };
    return sendOk(ctx, null);
}

pub fn handleRTCMeetingUnmute(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const UnmuteReq = struct {
        roomID: []const u8,
        userID: []const u8,
    };
    const req = ctx.bindJson(UnmuteReq) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    rtc_pers.setParticipantFlag(req.roomID, req.userID, "is_muted", false) catch |err| {
        return sendFail(ctx, core.ErrorCode.rtc_base, @errorName(err));
    };
    return sendOk(ctx, null);
}

pub fn handleRTCMeetingVideoOff(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const VideoReq = struct {
        roomID: []const u8,
        userID: []const u8,
    };
    const req = ctx.bindJson(VideoReq) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    rtc_pers.setParticipantFlag(req.roomID, req.userID, "is_video_on", false) catch |err| {
        return sendFail(ctx, core.ErrorCode.rtc_base, @errorName(err));
    };
    return sendOk(ctx, null);
}

pub fn handleRTCMeetingVideoOn(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const VideoReq = struct {
        roomID: []const u8,
        userID: []const u8,
    };
    const req = ctx.bindJson(VideoReq) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    rtc_pers.setParticipantFlag(req.roomID, req.userID, "is_video_on", true) catch |err| {
        return sendFail(ctx, core.ErrorCode.rtc_base, @errorName(err));
    };
    return sendOk(ctx, null);
}

// ============================================================
// SFU webhook bridge (public endpoint + shared secret)
// ============================================================

/// Constant-time shared-secret comparison (length mismatch is still an early
/// reject; the secret length is not sensitive).
fn secretEqual(provided: []const u8, expected: []const u8) bool {
    if (provided.len != expected.len) return false;
    var diff: u8 = 0;
    for (provided, expected) |a, b| diff |= a ^ b;
    return diff == 0;
}

/// Push one room-roster event to `recipients` on both channels clients watch:
/// 1004 (protobuf SignalResp, existing signalling path) and 2001 (notification
/// push, what the official SDK surfaces as `notificationMsgs`).
fn notifyRoomEvent(room_id: []const u8, actor: []const u8, event: []const u8, recipients: []const []const u8) void {
    if (recipients.len == 0) return;
    const allocator = core.getAllocator();
    const payload = std.json.Stringify.valueAlloc(allocator, .{
        .event = event,
        .roomID = room_id,
        .userID = actor,
    }, .{}) catch return;
    defer allocator.free(payload);

    // 1004: server-originated signal (signal_type 0 = state event; the JSON
    // data field carries the concrete change).
    ws_module.pushSignalToUsers(recipients, room_id, 0, actor, payload);

    const now = core.unixNowSeconds();
    const conversation_id = std.fmt.allocPrint(allocator, "n_{s}", .{room_id}) catch return;
    defer allocator.free(conversation_id);
    for (recipients) |uid| {
        const msg = sdkws.MsgData{
            .send_id = "system",
            .recv_id = uid,
            .content_type = 2001, // business notification
            .session_type = 3, // notification
            .content = payload,
            .send_time = now,
            .create_time = now,
            .sender_nickname = "System",
        };
        ws_module.pushNotificationProtobuf(uid, conversation_id, msg);
    }
}

/// Notify every participant except the actor (join/leave announcements).
fn notifyRoomPeers(room_id: []const u8, actor: []const u8, event: []const u8, ids: []const []const u8) void {
    const allocator = core.getAllocator();
    var peers = std.ArrayList([]const u8).empty;
    defer peers.deinit(allocator);
    for (ids) |uid| {
        if (!std.mem.eql(u8, uid, actor)) peers.append(allocator, uid) catch {};
    }
    notifyRoomEvent(room_id, actor, event, peers.items);
}

/// `POST /rtc-meeting/sfu/webhook` — SFU (or a thin SFU bridge) reports room
/// lifecycle. Auth is a shared secret header, not a zim token: the caller is
/// infrastructure, and this path is whitelisted as public.
///
/// Idempotency: SFU webhooks are at-least-once. Inserts use ON CONFLICT DO
/// NOTHING and deletes are no-ops on replay; pushes are emitted only when the
/// projection actually changed (`rtc_sfu.planWebhook`), so a replayed event
/// does not re-notify the room.
pub fn handleRTCMeetingSfuWebhook(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const cfg = config_mod.getConfig().rtc;
    if (cfg.webhook_secret.len == 0) {
        return sendFail(ctx, 503, "SFU webhook is not configured");
    }
    const provided = ctx.header("x-sfu-secret") orelse "";
    if (!secretEqual(provided, cfg.webhook_secret)) {
        return sendFail(ctx, 401, "Unauthorized");
    }
    const body = ctx.body orelse return sendFail(ctx, 400, "empty body");
    if (body.len > sfu_webhook_max_body) {
        return sendFail(ctx, 413, "payload too large");
    }

    const event = rtc_sfu.parseWebhook(core.getAllocator(), body) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    const event_name = @tagName(event.kind);

    switch (event.kind) {
        .ignored => return sendOk(ctx, .{ .handled = false, .event = event_name }),

        .participant_joined => {
            if (event.room.len == 0 or event.user_id.len == 0) {
                return sendOk(ctx, .{ .handled = false, .event = event_name });
            }
            if ((rtc_pers.getMeeting(event.room) catch null) == null) {
                return sendOk(ctx, .{ .handled = false, .event = event_name, .reason = "unknown_room" });
            }
            const already = rtc_pers.participantExists(event.room, event.user_id);
            _ = rtc_pers.addParticipant(event.room, event.user_id) catch |err| {
                return sendFail(ctx, 503, @errorName(err));
            };
            if (rtc_sfu.planWebhook(.participant_joined, already).notify) {
                const ids = rtc_pers.getParticipantIds(event.room) catch &.{};
                notifyRoomPeers(event.room, event.user_id, "rtc_participant_joined", ids);
            }
            return sendOk(ctx, .{ .handled = true, .event = event_name });
        },

        .participant_left => {
            if (event.room.len == 0 or event.user_id.len == 0) {
                return sendOk(ctx, .{ .handled = false, .event = event_name });
            }
            const was_member = rtc_pers.participantExists(event.room, event.user_id);
            rtc_pers.removeParticipant(event.room, event.user_id) catch |err| {
                return sendFail(ctx, 503, @errorName(err));
            };
            if (rtc_sfu.planWebhook(.participant_left, was_member).notify) {
                const ids = rtc_pers.getParticipantIds(event.room) catch &.{};
                notifyRoomPeers(event.room, event.user_id, "rtc_participant_left", ids);
            }
            return sendOk(ctx, .{ .handled = true, .event = event_name });
        },

        .room_finished => {
            if (event.room.len == 0) {
                return sendOk(ctx, .{ .handled = false, .event = event_name });
            }
            const ids = rtc_pers.getParticipantIds(event.room) catch &.{};
            const was_active = rtc_pers.endMeeting(event.room) catch |err| {
                return sendFail(ctx, 503, @errorName(err));
            };
            if (rtc_sfu.planWebhook(.room_finished, was_active).notify) {
                notifyRoomEvent(event.room, "", "rtc_room_finished", ids);
            }
            return sendOk(ctx, .{ .handled = true, .event = event_name });
        },
    }
}
