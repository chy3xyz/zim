# RTC Call / Meeting Client (Flutter)

Status: implemented in `ui/zimapp` against the zim `/rtc-meeting/*` API.
Media plane: LiveKit (`livekit_client 2.6.4`) behind a thin `RtcMediaService`
abstraction.

## Files

| File | Purpose |
|------|---------|
| `lib/pages/rtc/rtc_call_args.dart` | Route arguments (create vs join, invitees, group) |
| `lib/pages/rtc/rtc_api.dart` | `RtcApiClient` boundary + `HttpRtcApiClient` |
| `lib/pages/rtc/rtc_media_service.dart` | `RtcMediaService` abstraction + LiveKit impl |
| `lib/pages/rtc/rtc_call_logic.dart` | GetX controller (meeting lifecycle, media, roster, host controls) |
| `lib/pages/rtc/rtc_call_page.dart` | Full-screen call UI (loading/error/signalling-only/connected) |
| `lib/pages/rtc/widgets/participant_tile.dart` | Video/avatar tile |
| `lib/pages/rtc/widgets/rtc_controls.dart` | Bottom control bar |
| `lib/pages/rtc/widgets/invite_sheet.dart` | Friend/group-member invite picker |
| `lib/pages/rtc/rtc_call_binding.dart` | GetX binding |
| `lib/routes/app_routes.dart` | `AppRoutes.rtcCall = '/rtc_call'` |
| `lib/routes/app_navigator.dart` | `startRtcCall` / `startGroupRtcMeeting` / `startJoinRtcMeeting` / `startInstantRtcMeeting` |
| `openim_common/lib/src/apis.dart` | `Apis.rtc*` wrappers + `RtcApiException` |
| `openim_common/lib/src/urls.dart` | `/rtc-meeting/*` URLs |

## Entry points

- **1:1 chat**: phone icon in the chat title bar → sheet with 语音通话 / 视频通话.
- **Group chat**: phone icon in the chat title bar → group meeting (invites the
  current member list via `/rtc-meeting/invite`).
- **Conversation list**: `+` menu → 视频会议 (ad-hoc instant meeting).
- **Group setup**: 视频会议 item.
- **Meeting chat card** (`ChatMeetingView`): the “进入会议” row joins the room.
- **Route**: `/rtc_call` with `RtcCallArgs` (bindings create the controller).

## Call flow

1. `start()` creates a meeting (`/rtc-meeting/create`, host = current user) or
   fetches info when joining by room id.
2. Auto-invites `inviteeIDs` (best effort) and posts a clickable meeting
   card into the originating 1:1 chat / group so recipients can join from the
   message list.
3. `POST /rtc-meeting/join`:
   - `{sfuToken, sfuUrl, role}` → request mic/camera permissions, connect
     LiveKit, publish local tracks.
   - `data: null` → **signalling-only** state with a clear UI notice.
   - `errCode 503` (SFU misconfigured/not configured) → error state with the
     server message and a config hint.
4. Remote tracks/participants are projected into `RtcCallParticipant` rows via
   the media service listeners.
5. Host controls call the REST endpoints: layout, record/start|stop, mute,
   kick, transfer host, invite.
6. Leave → `/rtc-meeting/leave`; host may choose “结束会议” →
   `/rtc-meeting/close`.

## Controls

- Mic / camera toggle, camera flip, screen share (platform dependent).
- Local PiP; remote 1/2/4/9 grid (layout also persisted via
  `/rtc-meeting/set_layout`).
- Participant sheet with mute/unmute, kick, transfer host (host only).
- Recording indicator + start/stop (host only, requires media plane).
- Invite sheet with friend list or group members.
- Reconnect button (obtains a fresh join token) and error/participant states.

## Platform setup

- Android: `CAMERA`, `RECORD_AUDIO`, `MODIFY_AUDIO_SETTINGS`,
  `FOREGROUND_SERVICE_MEDIA_PROJECTION` are already declared.
- iOS: camera/microphone usage strings already existed; `UIBackgroundModes =
  audio` and the Podfile/platform are raised to iOS 13 (flutter_webrtc 1.3 /
  livekit requirement).
- macOS: `com.apple.security.device.camera` and
  `com.apple.security.device.audio-input` sandbox entitlements added.
- Audio session (`audio_session` speech mode) is configured on
  Android/iOS only; desktop/web rely on the media SDK.
- App lifecycle: on background the camera is paused (if on) and restored on
  resume; mic audio continues while the media server keeps the call.

## Backend / SFU configuration

The backend returns media access only when `[rtc]` is configured:

```ini
[rtc]
sfu_url = wss://livekit.example.com
api_key = ...
api_secret = ...
```

With `sfu_url` empty the deployment is signalling-only (`join` → `data:null`).
With `sfu_url` set but key/secret missing the join endpoint returns 503 and the
client shows the configuration hint.

## Tests

```bash
cd ui/zimapp
/Users/cborli/ws_flutter/flutter/bin/flutter pub get
/Users/cborli/ws_flutter/flutter/bin/flutter analyze   # 0 errors
/Users/cborli/ws_flutter/flutter/bin/flutter test      # 19 RTC tests
```

- `test/pages/rtc/rtc_call_logic_test.dart`: create/join/signalling-only/503,
  reconnect, mic/cam/screen toggles, roster resolution, host mute/kick,
  leave/close, layout, duration.
- `test/pages/rtc/rtc_call_page_test.dart`: loading, error, signalling-only,
  connected grid + local PiP + controls, screen-share stage, using a fake
  `RtcMediaService`.

## Known gaps

- **Incoming call ringing / invite toast**: the Dart WS client
  (`zim_sdk`) does not surface `1004` `SignalResp` frames and ignores raw
  `rtc_invite` text pushes. Recipients currently join from the meeting card
  message posted to the chat/group; there is no full-screen ring / accept UI
  yet. Wiring `1004` into the SDK is the next step.
- **Server-side mute/kick are roster flags only**: `/mute`, `/kick` update
  `rtc_participants`; they do not call LiveKit `RemoveParticipant` /
  `MutePublishedTrack`. The local UI hides/marks the participant, but the
  remote client may keep sending media until it leaves.
- **No participant list endpoint**: signalling-only rooms can only show the
  local participant and the room id. With a media plane the LiveKit roster is
  authoritative.
- **SFU not available in this workspace**: LiveKit was not deployed, so the
  media path is verified by the abstraction tests only; a staging LiveKit
  instance is required for a real two-device call.
- Screen share on mobile/desktop depends on platform support and permissions;
  failures show a toast and keep the call running.
