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
const ws_module = @import("../../websocket/api.zig");
const config_mod = @import("../../config/api.zig");
const sdkws = @import("sdkws");

const gw_root = @import("../root.zig");
const message_mod = @import("../../message/api.zig");
const rtc_pers = @import("../rtc/store.zig");
const rtc_sfu = @import("../rtc/sfu.zig");
const GatewayRoutes = @import("../handlers.zig").GatewayRoutes;
const helpers = @import("helpers.zig");
const sendOk = helpers.sendOk;
const sendFail = helpers.sendFail;
const dto = @import("../dto.zig");
const model = @import("../rtc/model.zig");

/// Max webhook body accepted from the SFU bridge (roster events are small).
const sfu_webhook_max_body = 64 * 1024;

/// `SignalResp.signal_type` values (Go rtc.proto / zim_sdk RtcSignalType).
const signal_invite: i32 = 1;
const signal_accept: i32 = 2;
const signal_reject: i32 = 3;
const signal_cancel: i32 = 5;

/// Test seam for server-originated 1004 frames: contract tests install a
/// capture sink so pushes can be asserted without a live WebSocket server.
/// Production leaves this null and frames go through the client registry.
pub const SignalObserver = *const fn (
    user_ids: []const []const u8,
    room_id: []const u8,
    signal_type: i32,
    from_user_id: []const u8,
    data: []const u8,
) void;

var g_signal_observer: ?SignalObserver = null;

pub fn setSignalObserver(observer: ?SignalObserver) void {
    g_signal_observer = observer;
}

fn pushSignal(
    user_ids: []const []const u8,
    room_id: []const u8,
    signal_type: i32,
    from_user_id: []const u8,
    data: []const u8,
) void {
    if (g_signal_observer) |observer| {
        observer(user_ids, room_id, signal_type, from_user_id, data);
        return;
    }
    ws_module.pushSignalToUsers(user_ids, room_id, signal_type, from_user_id, data);
}

/// JSON payload carried in `SignalResp.data` for call-control signals.
/// `video` distinguishes a video invite from a voice invite; `meetingName`
/// lets the callee render the ring without a second round-trip (the client
/// still falls back to `/rtc-meeting/info`). `groupID` is empty for 1:1
/// calls and lets the callee echo the group back on reject so the host gets
/// the group "rejected" tip.
fn callDataJson(allocator: std.mem.Allocator, video: bool, meeting_name: []const u8, group_id: []const u8) ![]u8 {
    return std.json.Stringify.valueAlloc(allocator, .{
        .video = video,
        .meetingName = meeting_name,
        .groupID = group_id,
    }, .{});
}

/// `SignalResp.data` for an accepted call: `{"video":<bool>}` (Go rtc.proto
/// call-control shape). The accepter's media kind tells the caller which UI
/// to show when no SFU media plane is available.
fn acceptDataJson(allocator: std.mem.Allocator, video: bool) ![]u8 {
    return std.json.Stringify.valueAlloc(allocator, .{ .video = video }, .{});
}

/// Resolve the caller from the token and require meeting-host authority.
/// Emits 401 (no/expired token), 404 (unknown/ended room) or 10005 (not the
/// host) and returns null in those cases. Roles beyond host do not exist in
/// the zim data model, so host is the only moderator.
fn requireHost(ctx: *http.Context, room_id: []const u8, forbidden_msg: []const u8) !?model.RtcMeeting {
    const caller = helpers.getAuthenticatedUserID(ctx) orelse {
        try sendFail(ctx, 401, "Unauthorized");
        return null;
    };
    const meeting = (rtc_pers.getMeeting(room_id) catch |err| {
        try sendFail(ctx, core.ErrorCode.rtc_base, @errorName(err));
        return null;
    }) orelse {
        try sendFail(ctx, 404, "Not Found");
        return null;
    };
    if (!std.mem.eql(u8, meeting.host_user_id, caller)) {
        try sendFail(ctx, core.ErrorCode.forbidden, forbidden_msg);
        return null;
    }
    return meeting;
}

/// Resolve the caller from the token. A body-supplied user id is accepted for
/// backward compatibility with shipped clients, but it must name the token
/// owner — impersonation is rejected with 10005. Returns null after emitting
/// 401 (no/expired token) or 10005 (body identity mismatch).
fn resolveActor(ctx: *http.Context, body_user_id: ?[]const u8, mismatch_msg: []const u8) !?[]const u8 {
    const caller = helpers.getAuthenticatedUserID(ctx) orelse {
        try sendFail(ctx, 401, "Unauthorized");
        return null;
    };
    if (body_user_id) |uid| {
        if (uid.len > 0 and !std.mem.eql(u8, uid, caller)) {
            try sendFail(ctx, core.ErrorCode.forbidden, mismatch_msg);
            return null;
        }
    }
    return caller;
}

/// True when the caller is the room host or a current participant. Used by
/// signalling, where the media/control plane must only accept frames from
/// users actually in the room.
fn isRoomParticipant(room_id: []const u8, caller: []const u8) bool {
    if (rtc_pers.participantExists(room_id, caller)) return true;
    const host = (rtc_pers.getHostUserId(room_id) catch null) orelse return false;
    return std.mem.eql(u8, host, caller);
}

/// Best-effort media-plane room teardown (the DB is already authoritative).
fn teardownSfuRoom(room_id: []const u8) void {
    var result = rtc_sfu.deleteRoom(core.getAllocator(), core.getIo(), config_mod.getConfig().rtc, room_id);
    defer result.deinit(core.getAllocator());
    switch (result) {
        .failed => |f| core.logJson(.{ .event = "rtc_sfu_delete_room_failed", .room = room_id, .err = f.text() }),
        else => {},
    }
}

/// Callee accepts an invite. Semantics (Phase 96):
/// - the caller identity is the token owner (a body `userID` for another user
///   is rejected instead of impersonated);
/// - the accepter is added to the durable roster (idempotent; unknown/ended
///   rooms keep the legacy 200 no-op);
/// - one 1004 `SignalResp` with `signalType=2`, `userID=accepter` and
///   `data={"video":<bool>}` is pushed to the host (and every other current
///   participant, deduplicated) so the outgoing page can mark the call
///   answered even when no SFU media is available. `video` defaults to true;
///   clients that accepted a voice call pass `false`.
pub fn handleRTCMeetingAccept(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const AcceptReq = struct {
        roomID: []const u8,
        userID: []const u8,
        /// Media kind accepted; omitted = video (meeting default).
        video: ?bool = null,
    };
    const req = ctx.bindJson(AcceptReq) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    const caller = helpers.getAuthenticatedUserID(ctx) orelse return sendFail(ctx, 401, "Unauthorized");
    if (!std.mem.eql(u8, caller, req.userID)) {
        return sendFail(ctx, core.ErrorCode.forbidden, "cannot accept on behalf of another user");
    }

    const added = rtc_pers.addParticipant(req.roomID, req.userID) catch |err| {
        return sendFail(ctx, core.ErrorCode.rtc_base, @errorName(err));
    };
    if (!added) return sendOk(ctx, null);

    const allocator = core.getAllocator();
    const meeting = (rtc_pers.getMeeting(req.roomID) catch null) orelse return sendOk(ctx, null);
    // Recipients: host first (the ringing caller), then every other joined
    // participant. The accepter is excluded (no self-echo).
    var recipients = std.ArrayList([]const u8).empty;
    defer recipients.deinit(allocator);
    const host = meeting.host_user_id;
    if (!std.mem.eql(u8, host, req.userID)) try recipients.append(allocator, host);
    const ids = rtc_pers.getParticipantIds(req.roomID) catch &.{};
    for (ids) |uid| {
        if (std.mem.eql(u8, uid, req.userID)) continue;
        var seen = false;
        for (recipients.items) |existing| {
            if (std.mem.eql(u8, existing, uid)) {
                seen = true;
                break;
            }
        }
        if (!seen) try recipients.append(allocator, uid);
    }

    const data = try acceptDataJson(allocator, req.video orelse true);
    defer allocator.free(data);
    if (recipients.items.len > 0) {
        pushSignal(recipients.items, req.roomID, signal_accept, req.userID, data);
    }
    return sendOk(ctx, null);
}

pub fn handleRTCMeetingClose(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const CloseReq = struct {
        roomID: []const u8,
        /// Legacy caller hint; must match the token identity when present.
        userID: ?[]const u8 = null,
    };
    const req = ctx.bindJson(CloseReq) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    const caller = (try resolveActor(ctx, req.userID, "cannot close a meeting on behalf of another user")) orelse return;
    // Host-only (consistent with kick/mute/cancel): 404 unknown room, 10005
    // for anyone else. The legacy map path silently ignored non-hosts, which
    // made the authorization gap invisible to clients.
    _ = (try requireHost(ctx, req.roomID, "only the meeting host may close the meeting")) orelse return;
    const closed = rtc_pers.closeMeeting(req.roomID, caller) catch |err| {
        return sendFail(ctx, core.ErrorCode.rtc_base, @errorName(err));
    };
    if (closed) {
        // Media plane teardown is best-effort: the meeting is already gone
        // for zim clients, and LiveKit also reaps idle rooms.
        teardownSfuRoom(req.roomID);
    }
    return sendOk(ctx, null);
}

pub fn handleRTCMeetingCreate(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const CreateReq = struct {
        /// Legacy host hint; defaults to the token identity and must match it
        /// when present (a room is always owned by its authenticated creator).
        hostUserID: ?[]const u8 = null,
        meetingName: []const u8,
    };
    const req = ctx.bindJson(CreateReq) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    const caller = (try resolveActor(ctx, req.hostUserID, "cannot create a meeting for another host")) orelse return;
    const room_id = gw_root.generateRoomID(core.getAllocator()) catch |err| {
        return sendFail(ctx, core.ErrorCode.rtc_meeting_create, @errorName(err));
    };
    rtc_pers.createMeeting(room_id, caller, req.meetingName) catch |err| switch (err) {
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

/// Roster fallback for signalling-only rooms (and for SFU rooms without a
/// webhook bridge): the durable participant table is the source of truth.
/// Authorization is stricter than the legacy control endpoints — the caller
/// token must belong to the host or to a current room participant.
pub fn handleRTCMeetingParticipants(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const ParticipantsReq = struct {
        roomID: []const u8,
    };
    const req = ctx.bindJson(ParticipantsReq) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    const caller = helpers.getAuthenticatedUserID(ctx) orelse return sendFail(ctx, 401, "Unauthorized");
    const meeting = (rtc_pers.getMeeting(req.roomID) catch |err| {
        return sendFail(ctx, core.ErrorCode.rtc_base, @errorName(err));
    }) orelse return sendFail(ctx, 404, "Not Found");

    const is_host = std.mem.eql(u8, meeting.host_user_id, caller);
    if (!is_host and !rtc_pers.participantExists(req.roomID, caller)) {
        return sendFail(ctx, core.ErrorCode.forbidden, "not a room participant");
    }

    const list = rtc_pers.listParticipants(req.roomID) catch |err| {
        return sendFail(ctx, core.ErrorCode.rtc_base, @errorName(err));
    };
    var items = std.ArrayList(@TypeOf(dto.participantToJson(undefined, ""))).empty;
    defer items.deinit(core.getAllocator());
    for (list) |participant| {
        const role = if (std.mem.eql(u8, participant.user_id, meeting.host_user_id)) "host" else "participant";
        items.append(core.getAllocator(), dto.participantToJson(participant, role)) catch {};
    }
    return sendOk(ctx, .{ .participants = items.items, .total = items.items.len });
}

/// Invite callees into a room. Delivery contract (Phase 95):
/// - one 1004 `SignalResp` per invitee with `signalType=1`, `userID=caller`
///   and `data={"video":<bool>,"meetingName":"..."}` — pushed through the WS
///   registry to every connection of each invited user, whether or not that
///   user already joined the room (WS delivery is best-effort when offline);
/// - the legacy bare `rtc_invite` JSON frame is kept for older local clients;
/// - invitees are recorded in `rtc_invites` so `/cancel` can ring them out
///   even though they never became participants.
pub fn handleRTCMeetingInvite(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const InviteReq = struct {
        roomID: []const u8,
        userIDs: [][]const u8,
        /// true = video call, false/omitted = voice call.
        video: ?bool = null,
        /// Optional override; defaults to the persisted meeting name.
        meetingName: ?[]const u8 = null,
        /// Optional group binding. Echoed in the signal payload so the callee's
        /// reject can tell the host this was a group meeting (group reject tip).
        groupID: ?[]const u8 = null,
        /// Legacy caller hint. The token identity is authoritative; a
        /// mismatching value is rejected instead of impersonated.
        userID: ?[]const u8 = null,
    };
    const req = ctx.bindJson(InviteReq) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    const caller = helpers.getAuthenticatedUserID(ctx) orelse return sendFail(ctx, 401, "Unauthorized");
    if (req.userID) |uid| {
        if (!std.mem.eql(u8, uid, caller)) {
            return sendFail(ctx, core.ErrorCode.forbidden, "cannot invite on behalf of another user");
        }
    }

    const allocator = core.getAllocator();
    const meeting = rtc_pers.getMeeting(req.roomID) catch null;
    const meeting_name: []const u8 = req.meetingName orelse (if (meeting) |m| m.meeting_name else "");
    const video = req.video orelse false;

    // Cancel fan-out bookkeeping; signalling must not fail because of it.
    if (meeting != null) {
        rtc_pers.recordInvites(req.roomID, caller, req.userIDs) catch |err| {
            core.logJson(.{ .event = "rtc_invite_record_failed", .room = req.roomID, .err = @errorName(err) });
        };
    }

    // Filter empty/self/duplicate ids (a ring to yourself is noise).
    var targets = std.ArrayList([]const u8).empty;
    defer targets.deinit(allocator);
    for (req.userIDs) |uid| {
        if (uid.len == 0 or std.mem.eql(u8, uid, caller)) continue;
        var duplicate = false;
        for (targets.items) |seen| {
            if (std.mem.eql(u8, seen, uid)) {
                duplicate = true;
                break;
            }
        }
        if (!duplicate) try targets.append(allocator, uid);
    }
    if (targets.items.len == 0) return sendOk(ctx, null);

    const data = try callDataJson(allocator, video, meeting_name, req.groupID orelse "");
    defer allocator.free(data);
    pushSignal(targets.items, req.roomID, signal_invite, caller, data);

    // Legacy local-client frame (1004 above remains the contract).
    if (std.json.Stringify.valueAlloc(allocator, .{ .event = "rtc_invite", .roomID = req.roomID }, .{})) |legacy| {
        defer allocator.free(legacy);
        for (targets.items) |uid| ws_module.pushToUser(uid, legacy);
    } else |_| {}
    return sendOk(ctx, null);
}

pub fn handleRTCMeetingJoin(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const JoinReq = struct {
        roomID: []const u8,
        /// Legacy caller hint; must match the token identity when present.
        userID: ?[]const u8 = null,
    };
    const req = ctx.bindJson(JoinReq) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    const caller = (try resolveActor(ctx, req.userID, "cannot join a room on behalf of another user")) orelse return;
    const meeting = rtc_pers.getMeeting(req.roomID) catch null;
    var role: []const u8 = "participant";
    if (meeting) |m| {
        if (std.mem.eql(u8, m.host_user_id, caller)) role = "host";
    }
    _ = rtc_pers.addParticipant(req.roomID, caller) catch |err| {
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
    // The SFU identity is the authenticated caller: a body userID can no
    // longer mint a media token for someone else.
    const access = rtc_sfu.sfuToken(core.getAllocator(), caller, req.roomID, role) catch |err| {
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

// ============================================================
// SFU enforcement for moderation actions (kick / mute / video)
// ============================================================
//
// The PostgreSQL update runs first and is authoritative. Media-plane error
// policy (documented contract):
// - signalling-only deployment (empty `[rtc] sfu_url`): 200 with
//   `{sfuApplied:false,sfuReason:"not_configured"}` — no media plane exists,
//   the participant row is the only enforcement;
// - `sfu_url` set without key/secret: 503 (operator misconfiguration);
// - SFU configured but the Twirp call failed: 503 with the SFU error text.
//   The DB change is already committed and these calls are idempotent, so a
//   client may safely retry the same request.

fn respondSfuUnavailable(ctx: *http.Context, cfg: config_mod.RtcConfig) !bool {
    if (rtc_sfu.isConfigured(cfg)) return false;
    if (rtc_sfu.isMisconfigured(cfg)) {
        try sendFail(ctx, 503, "SFU media plane is misconfigured (sfu_url requires api_key and api_secret)");
        return true;
    }
    try sendOk(ctx, .{ .sfuApplied = false, .sfuReason = "not_configured" });
    return true;
}

fn respondSfuResult(ctx: *http.Context, result: rtc_sfu.CallResult) !void {
    switch (result) {
        .ok => return sendOk(ctx, .{ .sfuApplied = true }),
        .skipped => return sendOk(ctx, .{ .sfuApplied = false, .sfuReason = "not_configured" }),
        .failed => |f| {
            // 404 means the SFU no longer knows the participant/track
            // (already disconnected or unpublished). The DB state is still
            // authoritative and a future join re-applies it, so this is a
            // non-fatal outcome rather than a failed moderation call.
            if (f.status == 404) {
                return sendOk(ctx, .{ .sfuApplied = false, .sfuReason = "not_connected" });
            }
            core.logJson(.{ .event = "rtc_sfu_moderation_failed", .status = f.status, .err = f.text() });
            return sendFail(ctx, 503, f.text());
        },
    }
}

/// Shared mute/unmute path: `trackSID` selects LiveKit's hard track mute;
/// without it the SFU revokes publish permission (see rtc_sfu.zig limits).
fn applyMute(
    ctx: *http.Context,
    room_id: []const u8,
    user_id: []const u8,
    muted: bool,
    track_sid: ?[]const u8,
) !void {
    const cfg = config_mod.getConfig().rtc;
    if (try respondSfuUnavailable(ctx, cfg)) return;
    var result = rtc_sfu.muteParticipant(core.getAllocator(), core.getIo(), cfg, room_id, user_id, muted, track_sid);
    defer result.deinit(core.getAllocator());
    return respondSfuResult(ctx, result);
}

/// LiveKit has no "mute camera by kind" admin call: video enforcement needs
/// the published video track SID. Without one the flag stays a DB/UI state and
/// the response says so explicitly instead of claiming the SFU was updated.
fn applyVideoMute(
    ctx: *http.Context,
    room_id: []const u8,
    user_id: []const u8,
    muted: bool,
    track_sid: ?[]const u8,
) !void {
    const cfg = config_mod.getConfig().rtc;
    if (try respondSfuUnavailable(ctx, cfg)) return;
    const sid = track_sid orelse return sendOk(ctx, .{ .sfuApplied = false, .sfuReason = "track_sid_required" });
    if (sid.len == 0) return sendOk(ctx, .{ .sfuApplied = false, .sfuReason = "track_sid_required" });
    var result = rtc_sfu.mutePublishedTrack(core.getAllocator(), core.getIo(), cfg, room_id, user_id, sid, muted);
    defer result.deinit(core.getAllocator());
    return respondSfuResult(ctx, result);
}

pub fn handleRTCMeetingKick(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const KickReq = struct {
        roomID: []const u8,
        userID: []const u8,
    };
    const req = ctx.bindJson(KickReq) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    const meeting = (try requireHost(ctx, req.roomID, "only the meeting host may kick participants")) orelse return;
    if (std.mem.eql(u8, req.userID, meeting.host_user_id)) {
        return sendFail(ctx, core.ErrorCode.forbidden, "the meeting host cannot be kicked");
    }
    rtc_pers.removeParticipant(req.roomID, req.userID) catch |err| {
        return sendFail(ctx, core.ErrorCode.rtc_base, @errorName(err));
    };
    const cfg = config_mod.getConfig().rtc;
    if (try respondSfuUnavailable(ctx, cfg)) return;
    var result = rtc_sfu.removeParticipant(core.getAllocator(), core.getIo(), cfg, req.roomID, req.userID);
    defer result.deinit(core.getAllocator());
    return respondSfuResult(ctx, result);
}

pub fn handleRTCMeetingLeave(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const LeaveReq = struct {
        roomID: []const u8,
        /// Legacy caller hint; must match the token identity when present.
        userID: ?[]const u8 = null,
    };
    const req = ctx.bindJson(LeaveReq) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    const caller = (try resolveActor(ctx, req.userID, "cannot leave a room on behalf of another user")) orelse return;
    rtc_pers.removeParticipant(req.roomID, caller) catch |err| {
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
        /// Optional LiveKit track SID for an immediate hard mute. Without it
        /// the SFU call revokes publish permission (LiveKit drops already
        /// published tracks when their source is no longer allowed).
        trackSID: ?[]const u8 = null,
    };
    const req = ctx.bindJson(MuteReq) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    _ = (try requireHost(ctx, req.roomID, "only the meeting host may mute participants")) orelse return;
    rtc_pers.setParticipantFlag(req.roomID, req.userID, "is_muted", true) catch |err| {
        return sendFail(ctx, core.ErrorCode.rtc_base, @errorName(err));
    };
    return applyMute(ctx, req.roomID, req.userID, true, req.trackSID);
}

pub fn handleRTCMeetingRecordStart(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const RecordReq = struct {
        roomID: []const u8,
    };
    const req = ctx.bindJson(RecordReq) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    _ = (try requireHost(ctx, req.roomID, "only the meeting host may start recording")) orelse return;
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
    const meeting = (try requireHost(ctx, req.roomID, "only the meeting host may stop recording")) orelse return;
    const record_id: ?[]const u8 = meeting.record_id;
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

/// Callee rejects/declines an invite. The host gets a targeted 1004
/// `SignalResp` (`signalType=3`, `userID=decliner`) so its ringing UI can stop
/// even when media never connected. The legacy bare `rtc_reject` frame is
/// still emitted for older local clients.
///
/// Group meetings additionally get a persisted 2001 business notification tip
/// (`content={"event":"rtc_rejected","roomID":...,"userID":...,"meetingName":...}`)
/// so the host's in-call UI can show "X declined" while the group call keeps
/// going. "Group" is inferred from an explicit request `groupID` (threaded
/// through the invite payload) or, as a fallback, a roster of more than two
/// participants (host + 2 others). A 1:1 reject only uses the 1004/legacy
/// frames — no notification row is created.
pub fn handleRTCMeetingReject(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const RejectReq = struct {
        roomID: []const u8,
        userID: []const u8,
        /// Group the meeting belongs to, when the invite carried one.
        groupID: ?[]const u8 = null,
    };
    const req = ctx.bindJson(RejectReq) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    const caller = helpers.getAuthenticatedUserID(ctx) orelse return sendFail(ctx, 401, "Unauthorized");
    if (!std.mem.eql(u8, caller, req.userID)) {
        return sendFail(ctx, core.ErrorCode.forbidden, "cannot reject on behalf of another user");
    }
    const host = rtc_pers.getHostUserId(req.roomID) catch |err| {
        return sendFail(ctx, core.ErrorCode.rtc_base, @errorName(err));
    } orelse return sendOk(ctx, null);
    if (std.mem.eql(u8, host, caller)) return sendOk(ctx, null);

    const allocator = core.getAllocator();
    const meeting = rtc_pers.getMeeting(req.roomID) catch null;
    const meeting_name: []const u8 = if (meeting) |m| m.meeting_name else "";
    const data = try callDataJson(allocator, false, meeting_name, req.groupID orelse "");
    defer allocator.free(data);
    pushSignal(&.{host}, req.roomID, signal_reject, caller, data);

    if (std.json.Stringify.valueAlloc(allocator, .{
        .event = "rtc_reject",
        .roomID = req.roomID,
        .userID = req.userID,
    }, .{})) |legacy| {
        defer allocator.free(legacy);
        ws_module.pushToUser(host, legacy);
    } else |_| {}

    // A group invitee declining must not end the meeting; the host only needs
    // an in-call tip. Persisted as a single-target business notification (2001)
    // so it also reaches a host that reconnects, and the SDKs surface `rtc_*`
    // business notifications on the RTC stream instead of caching them as chat
    // content.
    const group_id = req.groupID orelse "";
    const participant_ids = rtc_pers.getParticipantIds(req.roomID) catch &[_][]const u8{};
    if (group_id.len > 0 or participant_ids.len > 2) {
        sendGroupRejectTip(allocator, req.roomID, req.userID, meeting_name, host);
    }
    return sendOk(ctx, null);
}

/// Persist + push the group "rejected" tip to the host. Best-effort: the 1004
/// reject signal already stopped the ringing UI, and a failed tip must not turn
/// a successful reject into an HTTP error.
fn sendGroupRejectTip(
    allocator: std.mem.Allocator,
    room_id: []const u8,
    decliner: []const u8,
    meeting_name: []const u8,
    host: []const u8,
) void {
    const content = std.json.Stringify.valueAlloc(allocator, .{
        .event = "rtc_rejected",
        .roomID = room_id,
        .userID = decliner,
        .meetingName = meeting_name,
    }, .{}) catch return;
    defer allocator.free(content);
    if (message_mod.sendNotification("system", host, "", .business_notification, content)) |notif_msg| {
        message_mod.freeMessage(allocator, notif_msg);
    } else |err| {
        core.logJson(.{
            .event = "rtc_group_reject_tip_failed",
            .room = room_id,
            .err = @errorName(err),
        });
    }
}

/// Host cancels the call before (or while) it rings:
/// - verifies the caller is the current host (token identity, body hint must
///   match when supplied);
/// - pushes 1004 `signalType=5` to every participant + invitee;
/// - closes the room unconditionally. Chosen semantics: a cancelled call has
///   no owner, so an already-joined residual room would be an orphan. Clients
///   that want to continue create a new room.
pub fn handleRTCMeetingCancel(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const CancelReq = struct {
        roomID: []const u8,
        /// Optional; must match the token identity when present.
        userID: ?[]const u8 = null,
    };
    const req = ctx.bindJson(CancelReq) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    const caller = helpers.getAuthenticatedUserID(ctx) orelse return sendFail(ctx, 401, "Unauthorized");
    if (req.userID) |uid| {
        if (!std.mem.eql(u8, uid, caller)) {
            return sendFail(ctx, core.ErrorCode.forbidden, "cannot cancel on behalf of another user");
        }
    }

    const result = rtc_pers.cancelMeeting(req.roomID, caller) catch |err| {
        return sendFail(ctx, core.ErrorCode.rtc_base, @errorName(err));
    };
    switch (result) {
        .not_found => return sendFail(ctx, 404, "Not Found"),
        .forbidden => return sendFail(ctx, core.ErrorCode.forbidden, "only the meeting host may cancel"),
        .cancelled => |cancelled| {
            const allocator = core.getAllocator();
            if (cancelled.recipients.len > 0) {
                const data = try callDataJson(allocator, false, cancelled.meeting.meeting_name, "");
                defer allocator.free(data);
                pushSignal(cancelled.recipients, req.roomID, signal_cancel, caller, data);

                if (std.json.Stringify.valueAlloc(allocator, .{
                    .event = "rtc_cancel",
                    .roomID = req.roomID,
                    .userID = caller,
                }, .{})) |legacy| {
                    defer allocator.free(legacy);
                    for (cancelled.recipients) |uid| ws_module.pushToUser(uid, legacy);
                } else |_| {}
            }
            teardownSfuRoom(req.roomID);
            return sendOk(ctx, null);
        },
    }
}

pub fn handleRTCMeetingSetLayout(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const LayoutReq = struct {
        roomID: []const u8,
        layout: i32,
    };
    const req = ctx.bindJson(LayoutReq) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    _ = (try requireHost(ctx, req.roomID, "only the meeting host may change the layout")) orelse return;
    rtc_pers.setLayout(req.roomID, req.layout) catch |err| {
        return sendFail(ctx, core.ErrorCode.rtc_base, @errorName(err));
    };
    return sendOk(ctx, null);
}

pub fn handleRTCMeetingSignal(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    // Local name differs from sdkws.SignalReq: zmodu harden tracks identity
    // types by global name and sdkws.SignalReq carries user_id, so a same-name
    // body DTO would be misclassified as a request-body identity read.
    const RtcSignalBody = struct {
        roomID: []const u8,
        /// Legacy caller hint; must match the token identity when present.
        userID: ?[]const u8 = null,
        signal: []const u8,
    };
    const req = ctx.bindJson(RtcSignalBody) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    const caller = (try resolveActor(ctx, req.userID, "cannot signal on behalf of another user")) orelse return;
    // Only room members may inject signalling: the frame is delivered to every
    // other participant with `fromUserID=caller`.
    if (!isRoomParticipant(req.roomID, caller)) {
        return sendFail(ctx, core.ErrorCode.forbidden, "not a room participant");
    }
    const ids = rtc_pers.getParticipantIds(req.roomID) catch |err| {
        return sendFail(ctx, core.ErrorCode.rtc_base, @errorName(err));
    };
    // Structured serialization: the client-supplied signal is opaque JSON and
    // must not be interpolated into the envelope (JSON injection).
    const allocator = core.getAllocator();
    const msg = std.json.Stringify.valueAlloc(allocator, .{
        .event = "rtc_signal",
        .roomID = req.roomID,
        .fromUserID = caller,
        .signal = req.signal,
    }, .{}) catch |err| {
        return sendFail(ctx, core.ErrorCode.rtc_base, @errorName(err));
    };
    defer allocator.free(msg);
    for (ids) |uid| {
        if (!std.mem.eql(u8, uid, caller)) {
            ws_module.pushToUser(uid, msg);
        }
    }
    return sendOk(ctx, null);
}

pub fn handleRTCMeetingTransferHost(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const TransferReq = struct {
        roomID: []const u8,
        /// Legacy old-host hint; must match the token identity when present.
        oldHostUserID: ?[]const u8 = null,
        newHostUserID: []const u8,
    };
    const req = ctx.bindJson(TransferReq) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    const caller = (try resolveActor(ctx, req.oldHostUserID, "cannot transfer host authority on behalf of another user")) orelse return;
    // Host-only, checked against the token identity — the SQL where-clause
    // below then re-checks the current host atomically.
    _ = (try requireHost(ctx, req.roomID, "only the meeting host may transfer host authority")) orelse return;
    const moved = rtc_pers.transferHost(req.roomID, caller, req.newHostUserID) catch |err| {
        return sendFail(ctx, core.ErrorCode.rtc_base, @errorName(err));
    };
    if (!moved) return sendFail(ctx, 404, "Not Found");
    return sendOk(ctx, null);
}

pub fn handleRTCMeetingUnmute(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const UnmuteReq = struct {
        roomID: []const u8,
        userID: []const u8,
        trackSID: ?[]const u8 = null,
    };
    const req = ctx.bindJson(UnmuteReq) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    _ = (try requireHost(ctx, req.roomID, "only the meeting host may unmute participants")) orelse return;
    rtc_pers.setParticipantFlag(req.roomID, req.userID, "is_muted", false) catch |err| {
        return sendFail(ctx, core.ErrorCode.rtc_base, @errorName(err));
    };
    return applyMute(ctx, req.roomID, req.userID, false, req.trackSID);
}

pub fn handleRTCMeetingVideoOff(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const VideoReq = struct {
        roomID: []const u8,
        userID: []const u8,
        /// Optional SID of the published camera track (required for SFU
        /// enforcement; LiveKit cannot mute "the camera" without it).
        trackSID: ?[]const u8 = null,
    };
    const req = ctx.bindJson(VideoReq) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    _ = (try requireHost(ctx, req.roomID, "only the meeting host may disable participant video")) orelse return;
    rtc_pers.setParticipantFlag(req.roomID, req.userID, "is_video_on", false) catch |err| {
        return sendFail(ctx, core.ErrorCode.rtc_base, @errorName(err));
    };
    return applyVideoMute(ctx, req.roomID, req.userID, true, req.trackSID);
}

pub fn handleRTCMeetingVideoOn(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const VideoReq = struct {
        roomID: []const u8,
        userID: []const u8,
        trackSID: ?[]const u8 = null,
    };
    const req = ctx.bindJson(VideoReq) catch |err| {
        return sendFail(ctx, 400, @errorName(err));
    };
    _ = (try requireHost(ctx, req.roomID, "only the meeting host may enable participant video")) orelse return;
    rtc_pers.setParticipantFlag(req.roomID, req.userID, "is_video_on", true) catch |err| {
        return sendFail(ctx, core.ErrorCode.rtc_base, @errorName(err));
    };
    return applyVideoMute(ctx, req.roomID, req.userID, false, req.trackSID);
}

// ============================================================
// SFU webhook bridge (public endpoint + shared secret)
// ============================================================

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
    pushSignal(recipients, room_id, 0, actor, payload);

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
/// lifecycle. Auth is either the static bridge secret header
/// (`X-SFU-Secret`) or a LiveKit-signed webhook JWT (`Authorization:
/// Bearer`, `verifyLiveKitWebhook`): the caller is infrastructure, and
/// this path is whitelisted as public.
///
/// Idempotency: SFU webhooks are at-least-once. Inserts use ON CONFLICT DO
/// NOTHING and deletes are no-ops on replay; pushes are emitted only when the
/// projection actually changed (`rtc_sfu.planWebhook`), so a replayed event
/// does not re-notify the room.
pub fn handleRTCMeetingSfuWebhook(ctx: *http.Context, _: *GatewayRoutes.State) anyerror!void {
    const cfg = config_mod.getConfig().rtc;
    if (cfg.webhook_secret.len == 0 and cfg.api_secret.len == 0) {
        return sendFail(ctx, 503, "SFU webhook is not configured");
    }
    const body = ctx.body orelse return sendFail(ctx, 400, "empty body");
    if (body.len > sfu_webhook_max_body) {
        return sendFail(ctx, 413, "payload too large");
    }
    // Two auth channels: the static bridge secret header, or a real
    // LiveKit-signed webhook JWT (HS256 + sha256(body) claim). Either
    // one passing authorizes; both failing is a plain 401.
    var authorized = false;
    if (ctx.header("x-sfu-secret")) |provided| {
        authorized = cfg.webhook_secret.len > 0 and core.secretEquals(provided, cfg.webhook_secret);
    }
    if (!authorized) {
        if (ctx.header("authorization")) |auth| {
            authorized = rtc_sfu.verifyLiveKitWebhook(core.getAllocator(), cfg, auth, body, core.unixNowSeconds());
        }
    }
    if (!authorized) {
        return sendFail(ctx, 401, "Unauthorized");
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
