# RTC call-control signalling (Phase 95)

Server-originated call control travels as **1004 `SignalResp`** protobuf
frames, pushed to every live WebSocket connection of the target user
(best-effort: an offline callee misses the ring, matching OpenIM signalling).

Wire shape (`src/proto/sdkws.zig` / `zim_sdk` `RtcSignal`):

```proto
SignalResp {
  string room_id     = 1;
  int32  signal_type = 2; // 1=invite 2=accept 3=reject 4=hungUp 5=cancel
  string user_id     = 3; // actor (caller / decliner)
  string data        = 4; // JSON, see below
}
```

## Endpoints

| Endpoint | Request | 1004 emitted |
|---|---|---|
| `POST /rtc-meeting/invite` | `{roomID, userIDs, video?, meetingName?, userID?}` | type **1** to each invitee |
| `POST /rtc-meeting/reject` | `{roomID, userID}` | type **3** to the host |
| `POST /rtc-meeting/cancel` | `{roomID, userID?}` | type **5** to participants + invitees |
| `POST /rtc-meeting/accept` | `{roomID, userID}` | none (joins the roster; callee then calls `/join`) |

`userID` in invite/reject/cancel must match the token identity when supplied;
the token is authoritative. `video` defaults to `false` (voice call).

### `data` payloads

```json
{"video":true,"meetingName":"Weekly sync"}   // invite / cancel
{"video":false,"meetingName":"Weekly sync"}  // reject
```

Clients prefer `fromUserID` (the 1004 `user_id`) as the caller, and fall back
to `/rtc-meeting/info` when `meetingName` is empty. Legacy bare JSON frames
(`{"event":"rtc_invite","roomID":"..."}`, `rtc_reject`, `rtc_cancel`) are still
emitted for older local clients; 1004 is the contract.

## Cancel semantics

- Host-only (token identity; body `userID` is an optional consistency hint).
- Fan-out targets are `rtc_participants ∪ rtc_invites`, captured before the
  room is removed. Invitees are recorded by `/invite` in `rtc_invites`
  (migration `021_rtc_invites.sql`) precisely because callees that never
  joined have no participant row.
- The room is **always closed**, even when other users already joined: a
  cancelled call has no owner, and leaving an orphan room that keeps ringing
  is worse than ending it. Clients that want to continue create a new room.
- 404 for an unknown/ended room, 10005 for a non-host.

## Moderation authorization

`kick`, `mute`, `unmute`, `video_on`, `video_off` require the caller token to
be the **current host** (`rtc_meetings.host_user_id`) → otherwise 10005;
unknown room → 404; missing/invalid token → 401. There are no room-admin
roles in the zim data model, so host is the only moderator. A host cannot
kick itself (10005) — use `/leave` or `/close`.

## Tests

`src/tests.zig`:

- `handler contract: rtc invite pushes 1004 to unjoined callee with video payload`
- `handler contract: rtc cancel signals all invitees + closes room, host only`
- `handler contract: rtc reject pushes 1004 signalType=3 to host`
- `handler contract: rtc moderation endpoints are host-only`

Tests install `rtc_h.setSignalObserver` (a test-only capture sink) and assert
signal type, actor, target ids and JSON payload without a live WS server.
