//! RTC media plane — SFU adapter (LiveKit-first, SFU-agnostic).
//!
//! zim owns meeting lifecycle/authz; the SFU owns media transport. This file
//! is the only place that knows the SFU's wire shape:
//!
//! - access tokens: LiveKit-shaped JWT (HS256) with a `video` grant, signed
//!   locally with `[rtc] api_secret` (no SFU round-trip on join);
//! - room lifecycle + recording: LiveKit Twirp HTTP endpoints called through
//!   `curl` with a short-lived admin token (`Authorization: Bearer ...`);
//! - moderation (kick / mute): `RoomService/RemoveParticipant`,
//!   `RoomService/MutePublishedTrack` and `RoomService/UpdateParticipant`
//!   through the same curl + roomAdmin-token path.
//!
//! Swapping SFUs (mediasoup/Janus/Jitsi) means re-implementing the endpoint
//! paths/bodies here; handlers and persistence stay untouched.
//!
//! Deployment note: recording (`StartRoomCompositeEgress`) requires LiveKit
//! Egress to be deployed with an object-storage sink — the SFU writes
//! `filepath` to its configured bucket, zim only tracks the egress id.

const std = @import("std");
const core = @import("core");
const config_mod = @import("../../config/api.zig");

/// Reversible failure detail. The message is a fixed inline buffer: SFU call
/// failures must never depend on a second allocation (and handlers can forward
/// `text()` straight into an HTTP error without ownership bookkeeping).
pub const Failure = struct {
    /// HTTP status when the SFU answered; 0 for transport/spawn failures.
    status: u16 = 0,
    message_buf: [256]u8 = undefined,
    message_len: usize = 0,

    pub fn text(self: *const Failure) []const u8 {
        return self.message_buf[0..self.message_len];
    }
};

pub const CallResult = union(enum) {
    /// Response body (or, for `startRecording`, the egress id). Owned.
    ok: []const u8,
    /// `[rtc] sfu_url`/key/secret incomplete — media plane disabled.
    skipped,
    failed: Failure,

    pub fn deinit(self: CallResult, allocator: std.mem.Allocator) void {
        switch (self) {
            .ok => |body| allocator.free(body),
            .skipped, .failed => {},
        }
    }
};

pub const AccessToken = struct {
    token: []const u8,
    sfu_url: []const u8,

    pub fn deinit(self: AccessToken, allocator: std.mem.Allocator) void {
        allocator.free(self.token);
        allocator.free(self.sfu_url);
    }
};

/// SFU HTTP call budget. Kept short: these run synchronously on the request
/// path (join/create/close/record), so a hung SFU must not hang the gateway.
const curl_max_time_seconds = "5";
const curl_connect_timeout_seconds = "2";

pub fn isConfigured(cfg: config_mod.RtcConfig) bool {
    return cfg.sfu_url.len > 0 and cfg.api_key.len > 0 and cfg.api_secret.len > 0;
}

/// `sfu_url` set without key/secret: the operator intended a media plane but
/// it cannot work. Callers surface this as a readable 503 instead of silently
/// degrading to signalling-only (which is what an empty `sfu_url` means).
pub fn isMisconfigured(cfg: config_mod.RtcConfig) bool {
    return cfg.sfu_url.len > 0 and !isConfigured(cfg);
}

// ============================================================
// Access tokens (JWT HS256, base64url without padding)
// ============================================================

const jwt_header = "{\"alg\":\"HS256\",\"typ\":\"JWT\"}";

const VideoGrant = struct {
    room: []const u8,
    roomJoin: bool = true,
    canPublish: bool,
    canSubscribe: bool = true,
};

const UserClaims = struct {
    iss: []const u8,
    sub: []const u8,
    name: []const u8,
    nbf: i64,
    exp: i64,
    video: VideoGrant,
};

/// Server-to-server grants. LiveKit validates the `video` grant for every
/// admin call; room-scoped operations carry the room name.
const AdminClaimsCreate = struct {
    iss: []const u8,
    sub: []const u8,
    name: []const u8,
    nbf: i64,
    exp: i64,
    video: struct {
        roomCreate: bool = true,
    },
};

const AdminClaimsRoom = struct {
    iss: []const u8,
    sub: []const u8,
    name: []const u8,
    nbf: i64,
    exp: i64,
    video: struct {
        room: []const u8,
        roomAdmin: bool = true,
        roomRecord: bool = true,
    },
};

/// Egress stop does not know the room (only the egress id), so the grant is
/// scoped by capability rather than by room name.
const AdminClaimsGlobalRecord = struct {
    iss: []const u8,
    sub: []const u8,
    name: []const u8,
    nbf: i64,
    exp: i64,
    video: struct {
        roomRecord: bool = true,
    },
};

/// `viewer` joins without publish permission (webinar/large-meeting layout);
/// any other role (`host`, `participant`) may publish.
pub fn canPublishForRole(role: []const u8) bool {
    return !std.mem.eql(u8, role, "viewer");
}

/// Sign a LiveKit-shaped access token. `now_seconds` is injectable so tests
/// can assert the exact nbf/exp relationship.
pub fn issueToken(
    allocator: std.mem.Allocator,
    cfg: config_mod.RtcConfig,
    user_id: []const u8,
    room: []const u8,
    role: []const u8,
    now_seconds: i64,
) ![]const u8 {
    if (cfg.api_key.len == 0 or cfg.api_secret.len == 0) return error.SfuNotConfigured;
    const ttl: i64 = if (cfg.token_ttl_seconds == 0) 6 * 60 * 60 else @intCast(cfg.token_ttl_seconds);
    const claims = UserClaims{
        .iss = cfg.api_key,
        .sub = user_id,
        // Display name defaults to the identity; clients may override it
        // locally. Keeps the claim useful without a DB lookup on join.
        .name = user_id,
        .nbf = now_seconds,
        .exp = now_seconds + ttl,
        .video = .{
            .room = room,
            .roomJoin = true,
            .canPublish = canPublishForRole(role),
            .canSubscribe = true,
        },
    };
    const payload = try std.json.Stringify.valueAlloc(allocator, claims, .{});
    defer allocator.free(payload);
    return signPayload(allocator, cfg.api_secret, payload);
}

const GrantKind = enum { create, room_admin, record };

fn adminToken(
    allocator: std.mem.Allocator,
    cfg: config_mod.RtcConfig,
    kind: GrantKind,
    room: ?[]const u8,
    now_seconds: i64,
) ![]const u8 {
    const ttl = 5 * 60; // admin calls are short-lived by design
    const payload = switch (kind) {
        .create => blk: {
            const claims = AdminClaimsCreate{
                .iss = cfg.api_key,
                .sub = "zim-server",
                .name = "zim",
                .nbf = now_seconds,
                .exp = now_seconds + ttl,
                .video = .{},
            };
            break :blk try std.json.Stringify.valueAlloc(allocator, claims, .{});
        },
        .room_admin, .record => blk: {
            if (room) |room_id| {
                const claims = AdminClaimsRoom{
                    .iss = cfg.api_key,
                    .sub = "zim-server",
                    .name = "zim",
                    .nbf = now_seconds,
                    .exp = now_seconds + ttl,
                    .video = .{ .room = room_id },
                };
                break :blk try std.json.Stringify.valueAlloc(allocator, claims, .{});
            }
            const claims = AdminClaimsGlobalRecord{
                .iss = cfg.api_key,
                .sub = "zim-server",
                .name = "zim",
                .nbf = now_seconds,
                .exp = now_seconds + ttl,
                .video = .{},
            };
            break :blk try std.json.Stringify.valueAlloc(allocator, claims, .{});
        },
    };
    defer allocator.free(payload);
    return signPayload(allocator, cfg.api_secret, payload);
}

fn signPayload(allocator: std.mem.Allocator, secret: []const u8, payload: []const u8) ![]const u8 {
    const header_b64 = try base64Url(allocator, jwt_header);
    defer allocator.free(header_b64);
    const payload_b64 = try base64Url(allocator, payload);
    defer allocator.free(payload_b64);

    const signing_input = try std.fmt.allocPrint(allocator, "{s}.{s}", .{ header_b64, payload_b64 });
    defer allocator.free(signing_input);

    var mac: [std.crypto.auth.hmac.sha2.HmacSha256.mac_length]u8 = undefined;
    std.crypto.auth.hmac.sha2.HmacSha256.create(&mac, signing_input, secret);
    const signature_b64 = try base64Url(allocator, &mac);
    defer allocator.free(signature_b64);

    return std.fmt.allocPrint(allocator, "{s}.{s}", .{ signing_input, signature_b64 });
}

fn base64Url(allocator: std.mem.Allocator, input: []const u8) ![]u8 {
    const encoder = std.base64.url_safe_no_pad.Encoder;
    const out = try allocator.alloc(u8, encoder.calcSize(input.len));
    _ = encoder.encode(out, input);
    return out;
}

/// Issue a join token from the live `[rtc]` config and return the SFU URL the
/// client should dial. Errors: `error.SfuNotConfigured` when the media plane
/// is disabled/incomplete.
pub fn sfuToken(allocator: std.mem.Allocator, user_id: []const u8, room: []const u8, role: []const u8) !AccessToken {
    const cfg = config_mod.getConfig().rtc;
    if (!isConfigured(cfg)) return error.SfuNotConfigured;
    const token = try issueToken(allocator, cfg, user_id, room, role, core.unixNowSeconds());
    errdefer allocator.free(token);
    return .{
        .token = token,
        .sfu_url = try allocator.dupe(u8, cfg.sfu_url),
    };
}

// ============================================================
// SFU room / recording HTTP API (LiveKit Twirp over curl)
// ============================================================

pub const create_room_path = "/twirp/livekit.RoomService/CreateRoom";
pub const delete_room_path = "/twirp/livekit.RoomService/DeleteRoom";
pub const remove_participant_path = "/twirp/livekit.RoomService/RemoveParticipant";
pub const mute_published_track_path = "/twirp/livekit.RoomService/MutePublishedTrack";
pub const update_participant_path = "/twirp/livekit.RoomService/UpdateParticipant";
pub const start_recording_path = "/twirp/livekit.Egress/StartRoomCompositeEgress";
pub const stop_recording_path = "/twirp/livekit.Egress/StopEgress";

const CreateRoomBody = struct {
    name: []const u8,
};

const DeleteRoomBody = struct {
    room: []const u8,
};

const RemoveParticipantBody = struct {
    room: []const u8,
    identity: []const u8,
};

const MutePublishedTrackBody = struct {
    room: []const u8,
    identity: []const u8,
    trackSid: []const u8,
    muted: bool,
};

/// Subset of LiveKit's `ParticipantPermission`. `canSubscribe` is restated so
/// the server-side update does not accidentally strip subscription rights;
/// `canPublishData` is explicit because LiveKit replaces the permission object
/// wholesale and an absent bool would silently disable data messages.
const ParticipantPermission = struct {
    canPublish: bool,
    canPublishData: bool,
    canSubscribe: bool = true,
};

const UpdateParticipantBody = struct {
    room: []const u8,
    identity: []const u8,
    permission: ParticipantPermission,
};

const FileOutput = struct {
    fileType: []const u8 = "MP4",
    filepath: []const u8,
};

const StartRecordingBody = struct {
    roomName: []const u8,
    layout: []const u8 = "grid",
    fileOutputs: []const FileOutput,
};

const StopRecordingBody = struct {
    egressId: []const u8,
};

const EgressResponse = struct {
    egressId: ?[]const u8 = null,
};

/// Idempotent room creation. LiveKit also auto-creates a room on first join,
/// so callers treat failures as best-effort (logged, not fatal).
pub fn createRoom(allocator: std.mem.Allocator, io: std.Io, cfg: config_mod.RtcConfig, room: []const u8) CallResult {
    const body = std.json.Stringify.valueAlloc(allocator, CreateRoomBody{ .name = room }, .{}) catch {
        return oomFailure();
    };
    defer allocator.free(body);
    return call(allocator, io, cfg, .create, null, create_room_path, body);
}

/// Best-effort room teardown on meeting close. LiveKit's DeleteRoom is
/// guarded by `roomCreate` (not roomAdmin), so the grant here is create-scoped.
pub fn deleteRoom(allocator: std.mem.Allocator, io: std.Io, cfg: config_mod.RtcConfig, room: []const u8) CallResult {
    const body = std.json.Stringify.valueAlloc(allocator, DeleteRoomBody{ .room = room }, .{}) catch {
        return oomFailure();
    };
    defer allocator.free(body);
    return call(allocator, io, cfg, .create, null, delete_room_path, body);
}

/// Start a room-composite recording. On success `ok` carries the egress id
/// (stored as `rtc_meetings.record_id`); `skipped` means no SFU is configured
/// and the caller should keep its legacy local record id.
pub fn startRecording(allocator: std.mem.Allocator, io: std.Io, cfg: config_mod.RtcConfig, room: []const u8) CallResult {
    const filepath = std.fmt.allocPrint(allocator, "recordings/{s}/{d}.mp4", .{ room, core.unixNowSeconds() }) catch {
        return oomFailure();
    };
    defer allocator.free(filepath);
    const outputs = [_]FileOutput{.{ .filepath = filepath }};
    const body = std.json.Stringify.valueAlloc(allocator, StartRecordingBody{
        .roomName = room,
        .fileOutputs = &outputs,
    }, .{}) catch {
        return oomFailure();
    };
    defer allocator.free(body);

    const result = call(allocator, io, cfg, .record, room, start_recording_path, body);
    switch (result) {
        .ok => |response| {
            defer allocator.free(response);
            const egress_id = parseEgressId(allocator, response) catch {
                return oomFailure();
            };
            if (egress_id == null) {
                return .{ .failed = failure(0, "SFU recording response missing egressId", .{}) };
            }
            return .{ .ok = egress_id.? };
        },
        else => return result,
    }
}

/// Stop an egress. `egress_id` is whatever earlier `startRecording` returned.
pub fn stopRecording(allocator: std.mem.Allocator, io: std.Io, cfg: config_mod.RtcConfig, egress_id: []const u8) CallResult {
    const body = std.json.Stringify.valueAlloc(allocator, StopRecordingBody{ .egressId = egress_id }, .{}) catch {
        return oomFailure();
    };
    defer allocator.free(body);
    return call(allocator, io, cfg, .record, null, stop_recording_path, body);
}

fn parseEgressId(allocator: std.mem.Allocator, body: []const u8) !?[]const u8 {
    const parsed = std.json.parseFromSlice(EgressResponse, allocator, body, .{ .ignore_unknown_fields = true }) catch return null;
    defer parsed.deinit();
    const id = parsed.value.egressId orelse return null;
    if (id.len == 0) return null;
    return try allocator.dupe(u8, id);
}

// ============================================================
// Moderation (kick / mute) — LiveKit RoomService Twirp
// ============================================================
//
// LiveKit's admin surface is coarse: a room-scoped `roomAdmin` grant can
// remove a participant from the media session and mute individual published
// tracks. Two limitations are inherent to the protocol and are surfaced to
// callers by the handlers:
//
// - MutePublishedTrack needs the *track SID*, which only the client that
//   published the track knows. Without it zim falls back to
//   UpdateParticipant permission (`canPublish=false`), which LiveKit applies
//   as a publisher-side hard mute (new tracks refused, offending published
//   tracks dropped).
// - There is no "mute by kind" admin call; a video-only mute therefore also
//   needs the video track SID.

/// Kick one participant out of the SFU room (`RoomService/RemoveParticipant`).
/// LiveKit answers 404 when the identity is not connected; callers treat the
/// PostgreSQL removal as authoritative and report the SFU failure separately.
pub fn removeParticipant(
    allocator: std.mem.Allocator,
    io: std.Io,
    cfg: config_mod.RtcConfig,
    room: []const u8,
    identity: []const u8,
) CallResult {
    const body = std.json.Stringify.valueAlloc(allocator, RemoveParticipantBody{
        .room = room,
        .identity = identity,
    }, .{}) catch return oomFailure();
    defer allocator.free(body);
    return call(allocator, io, cfg, .room_admin, room, remove_participant_path, body);
}

/// Mute/unmute one published track by SID (`RoomService/MutePublishedTrack`).
/// This is the track-scoped hard mute; when the caller does not know the SID,
/// use `setParticipantCanPublish` (participant-level permission).
pub fn mutePublishedTrack(
    allocator: std.mem.Allocator,
    io: std.Io,
    cfg: config_mod.RtcConfig,
    room: []const u8,
    identity: []const u8,
    track_sid: []const u8,
    muted: bool,
) CallResult {
    const body = std.json.Stringify.valueAlloc(allocator, MutePublishedTrackBody{
        .room = room,
        .identity = identity,
        .trackSid = track_sid,
        .muted = muted,
    }, .{}) catch return oomFailure();
    defer allocator.free(body);
    return call(allocator, io, cfg, .room_admin, room, mute_published_track_path, body);
}

/// Participant-level publish permission (`RoomService/UpdateParticipant`).
/// Revoking `canPublish` is a publisher-side hard mute: LiveKit refuses new
/// tracks and drops already-published tracks whose source is no longer
/// allowed. This is the fallback when the moderator does not know the SID.
pub fn setParticipantCanPublish(
    allocator: std.mem.Allocator,
    io: std.Io,
    cfg: config_mod.RtcConfig,
    room: []const u8,
    identity: []const u8,
    can_publish: bool,
) CallResult {
    var update_body: UpdateParticipantBody = undefined;
    update_body.room = room;
    update_body.identity = identity;
    @field(update_body, "permission") = .{ .canPublish = can_publish, .canPublishData = can_publish };
    const body = std.json.Stringify.valueAlloc(allocator, update_body, .{}) catch return oomFailure();
    defer allocator.free(body);
    return call(allocator, io, cfg, .room_admin, room, update_participant_path, body);
}

/// Preferred mute path: hard-mute the reported track when the caller supplied
/// a SID, otherwise revoke publish permission. If the SID is stale (the
/// client unpublished the track while muted) the permission fallback still
/// enforces the moderator's intent instead of failing the whole action.
pub fn muteParticipant(
    allocator: std.mem.Allocator,
    io: std.Io,
    cfg: config_mod.RtcConfig,
    room: []const u8,
    identity: []const u8,
    muted: bool,
    track_sid: ?[]const u8,
) CallResult {
    if (track_sid) |sid| {
        if (sid.len > 0) {
            const scoped = mutePublishedTrack(allocator, io, cfg, room, identity, sid, muted);
            switch (scoped) {
                .ok, .skipped => return scoped,
                .failed => |primary| {
                    const fallback = setParticipantCanPublish(allocator, io, cfg, room, identity, !muted);
                    switch (fallback) {
                        .ok, .skipped => return fallback,
                        .failed => return .{ .failed = primary },
                    }
                },
            }
        }
    }
    return setParticipantCanPublish(allocator, io, cfg, room, identity, !muted);
}

/// Run one SFU HTTP call through `curl`. The body/URL are owned by the
/// allocator passed in; the returned slice is owned by the caller.
fn call(
    allocator: std.mem.Allocator,
    io: std.Io,
    cfg: config_mod.RtcConfig,
    grant: GrantKind,
    room: ?[]const u8,
    path: []const u8,
    body: []const u8,
) CallResult {
    if (!isConfigured(cfg)) return .skipped;

    const token = adminToken(allocator, cfg, grant, room, core.unixNowSeconds()) catch {
        return .{ .failed = failure(0, "SFU admin token generation failed", .{}) };
    };
    defer allocator.free(token);

    // Curl `--config` keeps the bearer token out of argv (the body/URL stay on
    // the command line — they carry no credentials). Written 0600 and deleted
    // as soon as the child exits.
    const auth_header = std.fmt.allocPrint(allocator, "Authorization: Bearer {s}", .{token}) catch {
        return oomFailure();
    };
    defer allocator.free(auth_header);
    const headers = [_][]const u8{ auth_header, "Content-Type: application/json", "Accept: application/json" };
    const curl_cfg_path = core.writeCurlHeaderConfig(io, allocator, &headers) catch {
        return .{ .failed = failure(0, "SFU curl config could not be created", .{}) };
    };
    defer {
        core.deletePrivateTempFile(io, curl_cfg_path);
        allocator.free(curl_cfg_path);
    }

    const base = std.mem.trimEnd(u8, cfg.sfu_url, "/");
    const url = std.fmt.allocPrint(allocator, "{s}{s}", .{ base, path }) catch {
        return oomFailure();
    };
    defer allocator.free(url);

    const argv = [_][]const u8{
        "curl",
        "-sS",
        "--max-time",
        curl_max_time_seconds,
        "--connect-timeout",
        curl_connect_timeout_seconds,
        // Presigned/local deployments often sit behind proxy env vars; an
        // SFU on an internal network must be reached directly.
        "--noproxy",
        "*",
        "-w",
        "\n%{http_code}",
        "-X",
        "POST",
        "--config",
        curl_cfg_path,
        "-d",
        body,
        url,
    };

    const result = std.process.run(allocator, io, .{
        .argv = &argv,
        .stdout_limit = .limited(64 * 1024),
        .stderr_limit = .limited(4 * 1024),
    }) catch |err| {
        return .{ .failed = failure(0, "SFU request could not start: {s}", .{@errorName(err)}) };
    };
    defer allocator.free(result.stdout);
    defer allocator.free(result.stderr);

    switch (result.term) {
        .exited => |code| {
            if (code == 28) {
                return .{ .failed = failure(0, "SFU request timed out after {s}s", .{curl_max_time_seconds}) };
            }
            if (code != 0) {
                const detail = std.mem.trim(u8, result.stderr, " \t\r\n");
                return .{ .failed = failure(0, "SFU request failed (curl exit {d}): {s}", .{ code, truncate(detail, 160) }) };
            }
        },
        else => return .{ .failed = failure(0, "SFU request terminated abnormally", .{}) },
    }

    const split = std.mem.lastIndexOfScalar(u8, result.stdout, '\n') orelse {
        return .{ .failed = failure(0, "SFU response missing HTTP status", .{}) };
    };
    const response_body = std.mem.trimEnd(u8, result.stdout[0..split], " \t\r\n");
    const status = std.fmt.parseInt(u16, std.mem.trim(u8, result.stdout[split + 1 ..], " \t\r\n"), 10) catch {
        return .{ .failed = failure(0, "SFU response carried a malformed HTTP status", .{}) };
    };

    if (status >= 200 and status < 300) {
        return .{ .ok = allocator.dupe(u8, response_body) catch return oomFailure() };
    }
    return .{ .failed = failure(status, "SFU returned HTTP {d}: {s}", .{ status, truncate(response_body, 160) }) };
}

fn truncate(s: []const u8, max: usize) []const u8 {
    if (s.len <= max) return s;
    return s[0..max];
}

fn failure(status: u16, comptime fmt: []const u8, args: anytype) Failure {
    var out = Failure{ .status = status };
    const text = std.fmt.bufPrint(&out.message_buf, fmt, args) catch "";
    out.message_len = text.len;
    return out;
}

fn oomFailure() CallResult {
    return .{ .failed = failure(0, "SFU call failed (out of memory)", .{}) };
}

// ============================================================
// Webhook events (SFU → zim). LiveKit payloads are the canonical shape;
// flat `{event,roomID,userID}` payloads are accepted from thin bridges.
// ============================================================

pub const WebhookKind = enum { participant_joined, participant_left, room_finished, ignored };

pub const WebhookEvent = struct {
    kind: WebhookKind,
    /// Allocated (caller frees) — empty for ignored/malformed events.
    room: []const u8,
    user_id: []const u8,

    pub fn deinit(self: WebhookEvent, allocator: std.mem.Allocator) void {
        allocator.free(self.room);
        allocator.free(self.user_id);
    }
};

pub fn kindFromEventName(event: []const u8) WebhookKind {
    if (std.mem.eql(u8, event, "participant_joined")) return .participant_joined;
    if (std.mem.eql(u8, event, "participant_left")) return .participant_left;
    if (std.mem.eql(u8, event, "room_finished")) return .room_finished;
    return .ignored;
}

/// Parse an SFU webhook body into a normalized event. Unknown events parse as
/// `.ignored` with empty fields so the endpoint can ack them idempotently.
pub fn parseWebhook(allocator: std.mem.Allocator, body: []const u8) !WebhookEvent {
    var parsed = std.json.parseFromSlice(std.json.Value, allocator, body, .{}) catch {
        return ignoredEvent(allocator);
    };
    defer parsed.deinit();
    if (parsed.value != .object) return ignoredEvent(allocator);
    const obj = parsed.value.object;

    const event_name = firstString(obj, &.{ "event", "eventType", "type" }) orelse "";
    const kind = kindFromEventName(event_name);

    var room: []const u8 = "";
    if (firstString(obj, &.{ "roomID", "room_id", "roomName" })) |flat_room| {
        room = flat_room;
    } else if (obj.get("room")) |room_value| {
        switch (room_value) {
            .string => |s| room = s,
            .object => |room_obj| {
                // LiveKit: room.name is the name zim passed at CreateRoom;
                // room.sid is a fallback for bridges that drop the name.
                if (room_obj.get("name")) |v| {
                    if (v == .string) room = v.string;
                }
                if (room.len == 0) {
                    if (room_obj.get("sid")) |v| {
                        if (v == .string) room = v.string;
                    }
                }
            },
            else => {},
        }
    }

    var user_id: []const u8 = "";
    if (firstString(obj, &.{ "userID", "user_id", "identity" })) |flat_user| {
        user_id = flat_user;
    } else if (obj.get("participant")) |participant_value| {
        if (participant_value == .object) {
            if (firstString(participant_value.object, &.{ "identity", "userID", "user_id" })) |identity| {
                user_id = identity;
            }
        }
    }

    return .{
        .kind = kind,
        .room = try allocator.dupe(u8, room),
        .user_id = try allocator.dupe(u8, user_id),
    };
}

fn ignoredEvent(allocator: std.mem.Allocator) !WebhookEvent {
    return .{
        .kind = .ignored,
        .room = try allocator.dupe(u8, ""),
        .user_id = try allocator.dupe(u8, ""),
    };
}

fn firstString(obj: std.json.ObjectMap, keys: []const []const u8) ?[]const u8 {
    for (keys) |key| {
        if (obj.get(key)) |value| {
            switch (value) {
                .string => |s| return s,
                else => {},
            }
        }
    }
    return null;
}

fn sha256Hex(data: []const u8) [64]u8 {
    var hash: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(data, &hash, .{});
    return std.fmt.bytesToHex(hash, .lower);
}

/// Verify a LiveKit-signed webhook: `Authorization: Bearer <JWT>` HS256
/// with `[rtc] api_secret`, `iss == api_key`, not expired, and the
/// `sha256` claim equal to hex(SHA-256(body)) — the exact scheme real
/// LiveKit servers use. Any malformation is simply `false` (the caller
/// answers 401); this runs on the public webhook path, so it must never
/// error-propagate parser failures as 500s.
pub fn verifyLiveKitWebhook(
    allocator: std.mem.Allocator,
    cfg: config_mod.RtcConfig,
    auth_header: []const u8,
    body: []const u8,
    now_seconds: i64,
) bool {
    if (cfg.api_key.len == 0 or cfg.api_secret.len == 0) return false;
    if (!std.mem.startsWith(u8, auth_header, "Bearer ")) return false;
    const token = auth_header["Bearer ".len..];

    const first_dot = std.mem.indexOfScalar(u8, token, '.') orelse return false;
    const last_dot = std.mem.lastIndexOfScalar(u8, token, '.') orelse return false;
    if (first_dot == last_dot) return false;
    const signing_input = token[0..last_dot];
    const sig_b64 = token[last_dot + 1 ..];
    if (sig_b64.len == 0) return false;

    var mac: [std.crypto.auth.hmac.sha2.HmacSha256.mac_length]u8 = undefined;
    std.crypto.auth.hmac.sha2.HmacSha256.create(&mac, signing_input, cfg.api_secret);
    const expected_b64 = base64Url(allocator, &mac) catch return false;
    defer allocator.free(expected_b64);
    if (!core.secretEquals(sig_b64, expected_b64)) return false;

    const payload_b64 = token[first_dot + 1 .. last_dot];
    const payload = decodeSegment(allocator, payload_b64) catch return false;
    defer allocator.free(payload);
    var parsed = std.json.parseFromSlice(std.json.Value, allocator, payload, .{}) catch return false;
    defer parsed.deinit();
    if (parsed.value != .object) return false;
    const obj = parsed.value.object;

    const iss = obj.get("iss") orelse return false;
    if (iss != .string or !core.secretEquals(iss.string, cfg.api_key)) return false;

    const exp = obj.get("exp") orelse return false;
    const exp_val: i64 = switch (exp) {
        .integer => |i| i,
        .float => |f| @as(i64, @intFromFloat(f)),
        else => return false,
    };
    if (exp_val <= now_seconds) return false;

    const sha_claim = obj.get("sha256") orelse return false;
    if (sha_claim != .string) return false;
    const body_hash = sha256Hex(body);
    if (!core.secretEquals(sha_claim.string, body_hash[0..])) return false;

    return true;
}

pub const WebhookPlan = struct {
    kind: WebhookKind,
    /// False when the event is a replay: state already converged, so no
    /// 1004/2001 push is emitted (webhooks are delivered at-least-once).
    notify: bool,
};

/// Pure idempotency mapping. `state_present` means "the row this event would
/// create/remove already exists" (participant membership for joined/left,
/// active meeting for room_finished).
pub fn planWebhook(kind: WebhookKind, state_present: bool) WebhookPlan {
    return .{
        .kind = kind,
        .notify = switch (kind) {
            .participant_joined => !state_present,
            .participant_left => state_present,
            .room_finished => state_present,
            .ignored => false,
        },
    };
}

// ============================================================
// Tests (kept in this file so the adapter owns its contract)
// ============================================================

const testing = std.testing;

fn testConfig(url: []const u8) config_mod.RtcConfig {
    return .{
        .sfu_url = url,
        .api_key = "devkey",
        .api_secret = "secret",
        .token_ttl_seconds = 6 * 60 * 60,
        .webhook_secret = "whsec",
    };
}

fn decodeSegment(allocator: std.mem.Allocator, segment: []const u8) ![]u8 {
    const size = try std.base64.url_safe_no_pad.Decoder.calcSizeForSlice(segment);
    const out = try allocator.alloc(u8, size);
    errdefer allocator.free(out);
    try std.base64.url_safe_no_pad.Decoder.decode(out, segment);
    return out;
}

fn payloadSegment(token: []const u8) []const u8 {
    const first = std.mem.indexOfScalar(u8, token, '.').?;
    const last = std.mem.lastIndexOfScalar(u8, token, '.').?;
    return token[first + 1 .. last];
}

test "rtc_sfu: JWT shape, claims and HS256 signature" {
    const allocator = testing.allocator;
    const cfg = testConfig("https://sfu.example.com");
    const now: i64 = 1_700_000_000;
    const token = try issueToken(allocator, cfg, "user-123", "room_abc", "host", now);
    defer allocator.free(token);

    var it = std.mem.splitScalar(u8, token, '.');
    const header_b64 = it.next().?;
    const payload_b64 = it.next().?;
    const sig_b64 = it.next().?;
    try testing.expect(it.next() == null);
    // base64url without padding: no '+'/'/'/'=' anywhere.
    for (token) |ch| {
        try testing.expect(ch != '+' and ch != '/' and ch != '=');
    }

    const header = try decodeSegment(allocator, header_b64);
    defer allocator.free(header);
    try testing.expectEqualStrings(jwt_header, header);

    const payload = try decodeSegment(allocator, payload_b64);
    defer allocator.free(payload);
    var parsed = try std.json.parseFromSlice(std.json.Value, allocator, payload, .{});
    defer parsed.deinit();
    const obj = parsed.value.object;
    try testing.expectEqualStrings("devkey", obj.get("iss").?.string);
    try testing.expectEqualStrings("user-123", obj.get("sub").?.string);
    try testing.expectEqualStrings("user-123", obj.get("name").?.string);
    try testing.expectEqual(now, obj.get("nbf").?.integer);
    try testing.expectEqual(now + 6 * 60 * 60, obj.get("exp").?.integer);

    const video = obj.get("video").?.object;
    try testing.expectEqualStrings("room_abc", video.get("room").?.string);
    try testing.expectEqual(true, video.get("roomJoin").?.bool);
    try testing.expectEqual(true, video.get("canPublish").?.bool);
    try testing.expectEqual(true, video.get("canSubscribe").?.bool);

    // Signature must verify with the configured secret (and not with another).
    const signing_input = token[0 .. token.len - sig_b64.len - 1];
    var mac: [std.crypto.auth.hmac.sha2.HmacSha256.mac_length]u8 = undefined;
    std.crypto.auth.hmac.sha2.HmacSha256.create(&mac, signing_input, cfg.api_secret);
    const expected_sig = try base64Url(allocator, &mac);
    defer allocator.free(expected_sig);
    try testing.expectEqualStrings(expected_sig, sig_b64);

    var bad_mac: [std.crypto.auth.hmac.sha2.HmacSha256.mac_length]u8 = undefined;
    std.crypto.auth.hmac.sha2.HmacSha256.create(&bad_mac, signing_input, "wrong-secret");
    const bad_sig = try base64Url(allocator, &bad_mac);
    defer allocator.free(bad_sig);
    try testing.expect(!std.mem.eql(u8, bad_sig, sig_b64));
}

test "rtc_sfu: token TTL and role permissions" {
    const allocator = testing.allocator;
    const cfg = testConfig("https://sfu.example.com");
    const now: i64 = 42;

    const cases = [_]struct { role: []const u8, can_publish: bool }{
        .{ .role = "host", .can_publish = true },
        .{ .role = "participant", .can_publish = true },
        .{ .role = "viewer", .can_publish = false },
    };
    for (cases) |case| {
        const token = try issueToken(allocator, cfg, "u1", "room_1", case.role, now);
        defer allocator.free(token);
        const payload = try decodeSegment(allocator, payloadSegment(token));
        defer allocator.free(payload);
        var parsed = try std.json.parseFromSlice(std.json.Value, allocator, payload, .{});
        defer parsed.deinit();
        const obj = parsed.value.object;
        try testing.expectEqual(@as(i64, cfg.token_ttl_seconds), obj.get("exp").?.integer - obj.get("nbf").?.integer);
        try testing.expectEqual(case.can_publish, obj.get("video").?.object.get("canPublish").?.bool);
    }

    // Default TTL when the config field is zero.
    var zero_cfg = cfg;
    zero_cfg.token_ttl_seconds = 0;
    const default_ttl = try issueToken(allocator, zero_cfg, "u4", "room_1", "participant", now);
    defer allocator.free(default_ttl);
    const ttl_payload = try decodeSegment(allocator, payloadSegment(default_ttl));
    defer allocator.free(ttl_payload);
    var ttl_parsed = try std.json.parseFromSlice(std.json.Value, allocator, ttl_payload, .{});
    defer ttl_parsed.deinit();
    try testing.expectEqual(@as(i64, 6 * 60 * 60), ttl_parsed.value.object.get("exp").?.integer - ttl_parsed.value.object.get("nbf").?.integer);

    // Expiry is absolute: a token minted at `now` is expired at now+ttl+1.
    const exp = ttl_parsed.value.object.get("exp").?.integer;
    try testing.expect(exp == now + 6 * 60 * 60);
    try testing.expect(now + 6 * 60 * 60 + 1 > exp);
}

test "rtc_sfu: sfuToken refuses an incomplete media plane" {
    const allocator = testing.allocator;
    try testing.expectError(error.SfuNotConfigured, sfuToken(allocator, "u1", "room_1", "host"));

    // Empty sfu_url is "signalling-only"; a URL without credentials is a
    // misconfiguration callers surface as a readable 503.
    try testing.expect(!isConfigured(.{}));
    try testing.expect(!isMisconfigured(.{}));
    try testing.expect(isMisconfigured(.{ .sfu_url = "https://sfu.example.com" }));
    try testing.expect(!isMisconfigured(testConfig("https://sfu.example.com")));
    try testing.expect(isConfigured(testConfig("https://sfu.example.com")));
}

test "rtc_sfu: webhook parsing (LiveKit nested + flat bridge shapes)" {
    const allocator = testing.allocator;

    const livekit_joined =
        \\{"event":"participant_joined","room":{"sid":"RM_1","name":"room_abc"},"participant":{"identity":"user-1"},"id":"EV_1"}
    ;
    var ev = try parseWebhook(allocator, livekit_joined);
    defer ev.deinit(allocator);
    try testing.expectEqual(WebhookKind.participant_joined, ev.kind);
    try testing.expectEqualStrings("room_abc", ev.room);
    try testing.expectEqualStrings("user-1", ev.user_id);

    const livekit_finished =
        \\{"event":"room_finished","room":{"sid":"RM_2","name":"room_xyz"},"participant":{}}
    ;
    var finished = try parseWebhook(allocator, livekit_finished);
    defer finished.deinit(allocator);
    try testing.expectEqual(WebhookKind.room_finished, finished.kind);
    try testing.expectEqualStrings("room_xyz", finished.room);
    try testing.expectEqualStrings("", finished.user_id);

    const flat_left =
        \\{"eventType":"participant_left","roomID":"room_flat","userID":"user-9"}
    ;
    var flat = try parseWebhook(allocator, flat_left);
    defer flat.deinit(allocator);
    try testing.expectEqual(WebhookKind.participant_left, flat.kind);
    try testing.expectEqualStrings("room_flat", flat.room);
    try testing.expectEqualStrings("user-9", flat.user_id);

    // LiveKit room identified only by sid (bridge dropped the name).
    const sid_only =
        \\{"event":"participant_joined","room":{"sid":"RM_only_sid"},"participant":{"identity":"u"}}
    ;
    var sid = try parseWebhook(allocator, sid_only);
    defer sid.deinit(allocator);
    try testing.expectEqualStrings("RM_only_sid", sid.room);

    var unknown = try parseWebhook(allocator, "{\"event\":\"track_published\",\"room\":{\"name\":\"r\"}}");
    defer unknown.deinit(allocator);
    try testing.expectEqual(WebhookKind.ignored, unknown.kind);

    // Malformed JSON acks as ignored instead of failing the webhook.
    var malformed = try parseWebhook(allocator, "not json");
    defer malformed.deinit(allocator);
    try testing.expectEqual(WebhookKind.ignored, malformed.kind);
}

test "rtc_sfu: webhook replay plan is idempotent" {
    // First delivery of participant_joined: row absent → apply + notify.
    var joined = planWebhook(.participant_joined, false);
    try testing.expect(joined.notify);
    // Replay: row present → no duplicate notification.
    joined = planWebhook(.participant_joined, true);
    try testing.expect(!joined.notify);

    // Left: only notify when a row was actually removed.
    try testing.expect(planWebhook(.participant_left, true).notify);
    try testing.expect(!planWebhook(.participant_left, false).notify);

    // Room finished: notify only when the meeting was still active.
    try testing.expect(planWebhook(.room_finished, true).notify);
    try testing.expect(!planWebhook(.room_finished, false).notify);

    try testing.expect(!planWebhook(.ignored, true).notify);
    try testing.expectEqual(WebhookKind.participant_joined, joined.kind);
}

test "rtc_sfu: LiveKit webhook JWT verification (valid/tampered/expired)" {
    const allocator = testing.allocator;
    const cfg = testConfig("https://sfu.example.com");
    const now: i64 = 1_700_000_100;
    const body = "{\"event\":\"participant_joined\",\"room\":{\"name\":\"r1\"},\"participant\":{\"identity\":\"u1\"}}";

    const mint = struct {
        fn mint(alloc: std.mem.Allocator, secret: []const u8, iss: []const u8, exp: i64, payload_body: []const u8) ![]const u8 {
            const hash = sha256Hex(payload_body);
            const claims = try std.json.Stringify.valueAlloc(alloc, .{
                .iss = iss,
                .exp = exp,
                .sha256 = hash[0..],
            }, .{});
            defer alloc.free(claims);
            return signPayload(alloc, secret, claims);
        }
    }.mint;

    const token = try mint(allocator, cfg.api_secret, cfg.api_key, now + 300, body);
    defer allocator.free(token);
    const auth = try std.fmt.allocPrint(allocator, "Bearer {s}", .{token});
    defer allocator.free(auth);
    // Positive: exact LiveKit scheme (HS256 + iss + exp + sha256(body)).
    try testing.expect(verifyLiveKitWebhook(allocator, cfg, auth, body, now));

    // Tampered body: sha256 claim no longer matches.
    try testing.expect(!verifyLiveKitWebhook(allocator, cfg, auth, "{\"event\":\"participant_left\"}", now));

    // Wrong signing secret.
    const bad_token = try mint(allocator, "wrong-secret", cfg.api_key, now + 300, body);
    defer allocator.free(bad_token);
    const bad_auth = try std.fmt.allocPrint(allocator, "Bearer {s}", .{bad_token});
    defer allocator.free(bad_auth);
    try testing.expect(!verifyLiveKitWebhook(allocator, cfg, bad_auth, body, now));

    // Expired token.
    const old_token = try mint(allocator, cfg.api_secret, cfg.api_key, now - 1, body);
    defer allocator.free(old_token);
    const old_auth = try std.fmt.allocPrint(allocator, "Bearer {s}", .{old_token});
    defer allocator.free(old_auth);
    try testing.expect(!verifyLiveKitWebhook(allocator, cfg, old_auth, body, now));

    // Wrong issuer even with a valid signature.
    const alien_token = try mint(allocator, cfg.api_secret, "other-key", now + 300, body);
    defer allocator.free(alien_token);
    const alien_auth = try std.fmt.allocPrint(allocator, "Bearer {s}", .{alien_token});
    defer allocator.free(alien_auth);
    try testing.expect(!verifyLiveKitWebhook(allocator, cfg, alien_auth, body, now));

    // Missing Bearer prefix / garbage.
    try testing.expect(!verifyLiveKitWebhook(allocator, cfg, token, body, now));
    try testing.expect(!verifyLiveKitWebhook(allocator, cfg, "Bearer not-a-jwt", body, now));
    try testing.expect(!verifyLiveKitWebhook(allocator, cfg, "", body, now));

    // Unconfigured media plane never verifies.
    try testing.expect(!verifyLiveKitWebhook(allocator, .{}, auth, body, now));
}

test "rtc_sfu: room grants are scoped and signed" {
    const allocator = testing.allocator;
    const cfg = testConfig("https://sfu.example.com");

    const delete_token = try adminToken(allocator, cfg, .room_admin, "room_abc", 100);
    defer allocator.free(delete_token);
    const payload = try decodeSegment(allocator, payloadSegment(delete_token));
    defer allocator.free(payload);
    var parsed = try std.json.parseFromSlice(std.json.Value, allocator, payload, .{});
    defer parsed.deinit();
    try testing.expectEqualStrings("zim-server", parsed.value.object.get("sub").?.string);
    const video = parsed.value.object.get("video").?.object;
    try testing.expectEqualStrings("room_abc", video.get("room").?.string);
    try testing.expectEqual(true, video.get("roomAdmin").?.bool);
    try testing.expectEqual(true, video.get("roomRecord").?.bool);

    const create_token = try adminToken(allocator, cfg, .create, null, 100);
    defer allocator.free(create_token);
    const create_payload = try decodeSegment(allocator, payloadSegment(create_token));
    defer allocator.free(create_payload);
    var create_parsed = try std.json.parseFromSlice(std.json.Value, allocator, create_payload, .{});
    defer create_parsed.deinit();
    try testing.expectEqual(true, create_parsed.value.object.get("video").?.object.get("roomCreate").?.bool);

    // StopEgress has no room context: capability-only grant.
    const stop_token = try adminToken(allocator, cfg, .record, null, 100);
    defer allocator.free(stop_token);
    const stop_payload = try decodeSegment(allocator, payloadSegment(stop_token));
    defer allocator.free(stop_payload);
    var stop_parsed = try std.json.parseFromSlice(std.json.Value, allocator, stop_payload, .{});
    defer stop_parsed.deinit();
    try testing.expectEqual(true, stop_parsed.value.object.get("video").?.object.get("roomRecord").?.bool);
}

// ---- Loopback fake SFU: proves the curl call shape end to end ----

const FakeSfu = struct {
    listener: std.Io.net.Server,
    running: std.atomic.Value(bool) = std.atomic.Value(bool).init(true),
    count: usize = 0,
    paths: [8][128]u8 = undefined,
    path_lens: [8]usize = .{ 0, 0, 0, 0, 0, 0, 0, 0 },
    bodies: [8][512]u8 = undefined,
    body_lens: [8]usize = .{ 0, 0, 0, 0, 0, 0, 0, 0 },
    auth: [8][512]u8 = undefined,
    auth_lens: [8]usize = .{ 0, 0, 0, 0, 0, 0, 0, 0 },

    fn run(self: *FakeSfu) void {
        const io = std.testing.io;
        while (self.running.load(.acquire)) {
            var fds = [_]std.posix.pollfd{.{ .fd = self.listener.socket.handle, .events = std.posix.POLL.IN, .revents = 0 }};
            const ready = std.posix.poll(&fds, 100) catch return;
            if (ready == 0) continue;
            const stream = self.listener.accept(io) catch return;
            self.handle(stream);
            stream.close(io);
        }
    }

    fn handle(self: *FakeSfu, stream: std.Io.net.Stream) void {
        const io = std.testing.io;
        var buf: [8192]u8 = undefined;
        var total: usize = 0;
        while (total < buf.len) {
            var chunks = [_][]u8{buf[total..]};
            const n = stream.read(io, &chunks) catch return;
            if (n == 0) break;
            total += n;
            if (std.mem.indexOf(u8, buf[0..total], "\r\n\r\n")) |head_end| {
                const head_len = head_end + 4;
                const content_len = findContentLength(buf[0..head_len]) orelse 0;
                if (total >= head_len + content_len) break;
            }
        }
        const head_end = std.mem.indexOf(u8, buf[0..total], "\r\n\r\n") orelse return;
        const head = buf[0..head_end];
        const body_start = head_end + 4;
        const content_len = findContentLength(head) orelse 0;
        const body = if (body_start + content_len <= total) buf[body_start .. body_start + content_len] else buf[body_start..total];

        const idx = self.count;
        if (idx < self.paths.len) {
            if (firstLinePath(head)) |path| {
                const len = @min(path.len, self.paths[idx].len);
                @memcpy(self.paths[idx][0..len], path[0..len]);
                self.path_lens[idx] = len;
            }
            if (headerValue(head, "authorization")) |value| {
                const len = @min(value.len, self.auth[idx].len);
                @memcpy(self.auth[idx][0..len], value[0..len]);
                self.auth_lens[idx] = len;
            }
            const blen = @min(body.len, self.bodies[idx].len);
            @memcpy(self.bodies[idx][0..blen], body[0..blen]);
            self.body_lens[idx] = blen;
        }
        self.count += 1;

        const response = if (std.mem.indexOf(u8, head, start_recording_path) != null)
            "{\"egressId\":\"EG_test123\",\"status\":\"EGRESS_ACTIVE\"}"
        else
            "{}";
        var write_buf: [1024]u8 = undefined;
        var writer = stream.writer(io, &write_buf);
        writer.interface.print(
            "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {d}\r\nConnection: close\r\n\r\n{s}",
            .{ response.len, response },
        ) catch return;
        writer.interface.flush() catch {};
    }

    fn findContentLength(head: []const u8) ?usize {
        const value = headerValue(head, "content-length") orelse return null;
        return std.fmt.parseInt(usize, std.mem.trim(u8, value, " \t\r\n"), 10) catch null;
    }

    fn firstLinePath(head: []const u8) ?[]const u8 {
        const line_end = std.mem.indexOf(u8, head, "\r\n") orelse head.len;
        const line = head[0..line_end];
        const first_space = std.mem.indexOfScalar(u8, line, ' ') orelse return null;
        const rest = line[first_space + 1 ..];
        const second_space = std.mem.indexOfScalar(u8, rest, ' ') orelse rest.len;
        return rest[0..second_space];
    }
};

fn headerValue(head: []const u8, name: []const u8) ?[]const u8 {
    var it = std.mem.splitSequence(u8, head, "\r\n");
    _ = it.next(); // request line
    while (it.next()) |line| {
        const colon = std.mem.indexOfScalar(u8, line, ':') orelse continue;
        const key = std.mem.trim(u8, line[0..colon], " \t");
        if (std.ascii.eqlIgnoreCase(key, name)) {
            return std.mem.trim(u8, line[colon + 1 ..], " \t");
        }
    }
    return null;
}

fn checkCapturedJwt(allocator: std.mem.Allocator, auth: []const u8, expected_grant: []const u8) !void {
    try testing.expect(std.mem.startsWith(u8, auth, "Bearer "));
    const token = auth["Bearer ".len..];
    const payload = try decodeSegment(allocator, payloadSegment(token));
    defer allocator.free(payload);
    var parsed = try std.json.parseFromSlice(std.json.Value, allocator, payload, .{});
    defer parsed.deinit();
    const video = parsed.value.object.get("video").?.object;
    try testing.expectEqual(true, video.get(expected_grant).?.bool);
}

test "rtc_sfu: create/record/stop/delete reach the SFU with the expected payloads" {
    const allocator = testing.allocator;

    const addr = try std.Io.net.IpAddress.parseIp4("127.0.0.1", 0);
    var fake = FakeSfu{ .listener = try addr.listen(testing.io, .{ .reuse_address = true }) };
    defer fake.listener.deinit(testing.io);
    const port = fake.listener.socket.address.getPort();

    var thread = try std.Thread.spawn(.{}, FakeSfu.run, .{&fake});
    defer {
        fake.running.store(false, .release);
        thread.join();
    }

    const url = try std.fmt.allocPrint(allocator, "http://127.0.0.1:{d}", .{port});
    defer allocator.free(url);
    const cfg = testConfig(url);

    // 1) CreateRoom
    var created = createRoom(allocator, testing.io, cfg, "room_wire");
    defer created.deinit(allocator);
    switch (created) {
        .ok => |body| try testing.expect(body.len > 0),
        .failed => |f| {
            std.debug.print("createRoom failed: {s}\n", .{f.text()});
            return error.TestUnexpectedResult;
        },
        .skipped => return error.TestUnexpectedResult,
    }
    try testing.expectEqual(@as(usize, 1), fake.count);
    try testing.expectEqualStrings(create_room_path, fake.paths[0][0..fake.path_lens[0]]);
    try testing.expectEqualStrings("{\"name\":\"room_wire\"}", fake.bodies[0][0..fake.body_lens[0]]);
    try checkCapturedJwt(allocator, fake.auth[0][0..fake.auth_lens[0]], "roomCreate");

    // 2) StartRoomCompositeEgress → egress id is what zim stores as record_id
    var started = startRecording(allocator, testing.io, cfg, "room_wire");
    defer started.deinit(allocator);
    switch (started) {
        .ok => |egress_id| try testing.expectEqualStrings("EG_test123", egress_id),
        .failed => |f| {
            std.debug.print("startRecording failed: {s}\n", .{f.text()});
            return error.TestUnexpectedResult;
        },
        .skipped => return error.TestUnexpectedResult,
    }
    try testing.expectEqualStrings(start_recording_path, fake.paths[1][0..fake.path_lens[1]]);
    const record_body = fake.bodies[1][0..fake.body_lens[1]];
    try testing.expect(std.mem.indexOf(u8, record_body, "\"roomName\":\"room_wire\"") != null);
    try testing.expect(std.mem.indexOf(u8, record_body, "\"fileOutputs\"") != null);
    try testing.expect(std.mem.indexOf(u8, record_body, "\"filepath\":\"recordings/room_wire/") != null);
    // LiveKit rejects outputs without an explicit file type.
    try testing.expectEqualStrings("MP4", (FileOutput{ .filepath = "x.mp4" }).fileType);
    try checkCapturedJwt(allocator, fake.auth[1][0..fake.auth_lens[1]], "roomRecord");

    // 3) StopEgress with the id returned by start
    var stopped = stopRecording(allocator, testing.io, cfg, "EG_test123");
    defer stopped.deinit(allocator);
    try testing.expect(stopped == .ok);
    try testing.expectEqualStrings(stop_recording_path, fake.paths[2][0..fake.path_lens[2]]);
    try testing.expectEqualStrings("{\"egressId\":\"EG_test123\"}", fake.bodies[2][0..fake.body_lens[2]]);

    // 4) DeleteRoom
    var deleted = deleteRoom(allocator, testing.io, cfg, "room_wire");
    defer deleted.deinit(allocator);
    try testing.expect(deleted == .ok);
    try testing.expectEqualStrings(delete_room_path, fake.paths[3][0..fake.path_lens[3]]);
    try testing.expectEqualStrings("{\"room\":\"room_wire\"}", fake.bodies[3][0..fake.body_lens[3]]);
    // DeleteRoom is create-scoped in LiveKit (EnsureCreatePermission).
    try checkCapturedJwt(allocator, fake.auth[3][0..fake.auth_lens[3]], "roomCreate");
}

test "rtc_sfu: kick/mute reach the SFU with Twirp shapes and roomAdmin grant" {
    const allocator = testing.allocator;

    const addr = try std.Io.net.IpAddress.parseIp4("127.0.0.1", 0);
    var fake = FakeSfu{ .listener = try addr.listen(testing.io, .{ .reuse_address = true }) };
    defer fake.listener.deinit(testing.io);
    const port = fake.listener.socket.address.getPort();

    var thread = try std.Thread.spawn(.{}, FakeSfu.run, .{&fake});
    defer {
        fake.running.store(false, .release);
        thread.join();
    }

    const url = try std.fmt.allocPrint(allocator, "http://127.0.0.1:{d}", .{port});
    defer allocator.free(url);
    const cfg = testConfig(url);

    // 1) Kick → RoomService/RemoveParticipant
    var kicked = removeParticipant(allocator, testing.io, cfg, "room_wire", "user-9");
    defer kicked.deinit(allocator);
    try testing.expect(kicked == .ok);
    try testing.expectEqualStrings(remove_participant_path, fake.paths[0][0..fake.path_lens[0]]);
    try testing.expectEqualStrings(
        "{\"room\":\"room_wire\",\"identity\":\"user-9\"}",
        fake.bodies[0][0..fake.body_lens[0]],
    );
    try checkCapturedJwt(allocator, fake.auth[0][0..fake.auth_lens[0]], "roomAdmin");

    // 2) Hard mute with a track SID → RoomService/MutePublishedTrack
    var track_muted = mutePublishedTrack(allocator, testing.io, cfg, "room_wire", "user-9", "TR_abc", true);
    defer track_muted.deinit(allocator);
    try testing.expect(track_muted == .ok);
    try testing.expectEqualStrings(mute_published_track_path, fake.paths[1][0..fake.path_lens[1]]);
    try testing.expectEqualStrings(
        "{\"room\":\"room_wire\",\"identity\":\"user-9\",\"trackSid\":\"TR_abc\",\"muted\":true}",
        fake.bodies[1][0..fake.body_lens[1]],
    );
    try checkCapturedJwt(allocator, fake.auth[1][0..fake.auth_lens[1]], "roomAdmin");

    // 3) No SID → participant-level permission fallback (UpdateParticipant)
    var perm_muted = muteParticipant(allocator, testing.io, cfg, "room_wire", "user-9", true, null);
    defer perm_muted.deinit(allocator);
    try testing.expect(perm_muted == .ok);
    try testing.expectEqualStrings(update_participant_path, fake.paths[2][0..fake.path_lens[2]]);
    const perm_body = fake.bodies[2][0..fake.body_lens[2]];
    try testing.expect(std.mem.indexOf(u8, perm_body, "\"permission\":{\"canPublish\":false") != null);
    try checkCapturedJwt(allocator, fake.auth[2][0..fake.auth_lens[2]], "roomAdmin");

    // 4) Unmute with the SID → MutePublishedTrack(muted=false)
    var track_unmuted = muteParticipant(allocator, testing.io, cfg, "room_wire", "user-9", false, "TR_abc");
    defer track_unmuted.deinit(allocator);
    try testing.expect(track_unmuted == .ok);
    try testing.expectEqualStrings(mute_published_track_path, fake.paths[3][0..fake.path_lens[3]]);
    try testing.expect(std.mem.indexOf(u8, fake.bodies[3][0..fake.body_lens[3]], "\"muted\":false") != null);
}

test "rtc_sfu: unreachable SFU maps to a readable failure" {
    const allocator = testing.allocator;
    // Bind then close: the port is free but guaranteed to refuse connections.
    const addr = try std.Io.net.IpAddress.parseIp4("127.0.0.1", 0);
    var probe = try addr.listen(testing.io, .{ .reuse_address = true });
    const port = probe.socket.address.getPort();
    probe.deinit(testing.io);

    const url = try std.fmt.allocPrint(allocator, "http://127.0.0.1:{d}", .{port});
    defer allocator.free(url);
    const cfg = testConfig(url);

    var result = createRoom(allocator, testing.io, cfg, "room_refused");
    defer result.deinit(allocator);
    switch (result) {
        .failed => |f| {
            try testing.expect(f.text().len > 0);
            try testing.expectEqual(@as(u16, 0), f.status);
        },
        else => return error.TestUnexpectedResult,
    }

    // Unconfigured media plane never spawns curl.
    var skipped = createRoom(allocator, testing.io, .{}, "room_skipped");
    defer skipped.deinit(allocator);
    try testing.expect(skipped == .skipped);
}
