import 'dart:async';

import 'package:audio_session/audio_session.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:openim_common/openim_common.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:zim_sdk/zim_sdk.dart' show OfflinePushInfo, OpenIM, RtcSignal;

import 'rtc_api.dart';
import 'rtc_call_args.dart';
import 'rtc_media_service.dart';

enum RtcCallStatus {
  idle,
  preparing,
  connecting,
  reconnecting,
  connected,
  signallingOnly,
  ended,
  error,
}

/// One row in the call UI. Combines the media-plane participant with the
/// backend meeting roster / IM profile information.
class RtcCallParticipant {
  final String userID;
  final String name;
  final String? faceURL;
  final RtcTrackRef? cameraTrack;
  final RtcTrackRef? screenTrack;
  final bool isCameraOn;
  final bool isMicOn;
  final bool isSpeaking;
  final bool isLocal;
  final bool isHost;

  const RtcCallParticipant({
    required this.userID,
    required this.name,
    this.faceURL,
    this.cameraTrack,
    this.screenTrack,
    this.isCameraOn = false,
    this.isMicOn = true,
    this.isSpeaking = false,
    this.isLocal = false,
    this.isHost = false,
  });

  RtcCallParticipant copyWith({
    String? name,
    bool? isMicOn,
    bool? isCameraOn,
    bool? isSpeaking,
    bool? isHost,
  }) =>
      RtcCallParticipant(
        userID: userID,
        name: name ?? this.name,
        faceURL: faceURL,
        cameraTrack: cameraTrack,
        screenTrack: screenTrack,
        isCameraOn: isCameraOn ?? this.isCameraOn,
        isMicOn: isMicOn ?? this.isMicOn,
        isSpeaking: isSpeaking ?? this.isSpeaking,
        isLocal: isLocal,
        isHost: isHost ?? this.isHost,
      );
}

typedef RtcProfileResolver = Future<Map<String, String>> Function(
  Set<String> userIDs,
);

typedef RtcPermissionRequester = Future<({bool microphone, bool camera})>
    Function({required bool camera});

/// Controller for one RTC call/meeting page.
///
/// Lifecycle: `start()` creates/joins the backend meeting, obtains the SFU
/// access token, requests device permissions and connects the media service.
/// The UI only watches reactive fields; all API/media interactions live here.
class RtcCallLogic extends GetxController with WidgetsBindingObserver {
  final RtcCallArgs args;
  final RtcApiClient _api;
  final RtcMediaService _media;
  final RtcProfileResolver? _profileResolver;
  final RtcPermissionRequester _permissionRequester;

  /// Mobile communication audio-session tuning. Disabled in tests (the
  /// platform channel has no handler under flutter_tester).
  final bool manageAudioSession;

  /// Call-control signal feed (1004 / legacy `rtc_*`). Defaults to the SDK
  /// broadcast stream; tests inject their own controller.
  final Stream<RtcSignal>? signalStream;

  /// Polling cadence for `/rtc-meeting/participants` while an outgoing
  /// signalling-only call is still ringing. The roster is the fallback
  /// "answered" detector when no SFU media plane exists. Disabled when zero.
  final Duration participantsPollInterval;

  /// Send a clickable meeting card into the originating chat after creating
  /// the room. The `/rtc-meeting/invite` call in [_inviteSilently] is the
  /// real-time ring (the SDK surfaces the `rtc_invite` frame / 1004 signal);
  /// the card remains the fallback entry point when the app is not running.
  final bool sendMeetingCard;

  RtcCallLogic({
    required this.args,
    RtcApiClient? api,
    RtcMediaService? media,
    RtcProfileResolver? profileResolver,
    RtcPermissionRequester? permissionRequester,
    this.manageAudioSession = true,
    this.sendMeetingCard = true,
    this.signalStream,
    this.participantsPollInterval = const Duration(seconds: 3),
  })  : _api = api ?? const HttpRtcApiClient(),
        _media = media ?? RtcMediaServiceFactory.create(),
        _profileResolver = profileResolver,
        _permissionRequester = permissionRequester ?? _requestDevicePermissions;

  final status = RtcCallStatus.idle.obs;
  final errorMessage = ''.obs;
  final connectingMessage = '正在准备会议…'.obs;
  final permissionWarning = ''.obs;
  final meeting = Rxn<RtcMeeting>();
  final roomID = ''.obs;
  final isHost = false.obs;
  final sfuRole = 'participant'.obs;
  final durationSeconds = 0.obs;
  final micOn = false.obs;
  final cameraOn = false.obs;
  final screenSharing = false.obs;
  final recording = false.obs;
  final layout = 1.obs;
  final participants = <RtcCallParticipant>[].obs;
  final localVideoTrack = Rxn<RtcTrackRef>();
  final localScreenTrack = Rxn<RtcTrackRef>();
  final remoteScreenTrack = Rxn<RtcTrackRef>();

  /// Set when the call page must close itself because the peer rejected or
  /// cancelled the call (1004 signalType 3 / 5).
  final dismissRequested = false.obs;

  /// Human-readable reason for [dismissRequested] (toast text).
  final peerEndReason = ''.obs;

  /// True once the peer answered: first remote SFU media, a 1004 accept
  /// signal (type=2), or a non-empty `/rtc-meeting/participants` roster while
  /// ringing. Reactive so the page's ringing label updates.
  final answered = false.obs;

  /// Last group tip ("X declined the invite", `rtc_rejected` 2001). The group
  /// call keeps going; the page may show this as a transient banner/toast.
  final rejectedTip = ''.obs;

  final _profiles = <String, String>{};
  final _profileAttempts = <String>{};
  final _serverMuted = <String>{};
  final _kicked = <String>{};

  /// Remote identities learned from the durable roster while there is no SFU
  /// media plane (participants polling / accept signal).
  final _signallingRoster = <String>{};

  Timer? _timer;
  Timer? _pollTimer;
  StreamSubscription<RtcSignal>? _signalSub;
  bool _started = false;
  bool _leaving = false;
  bool _reconnecting = false;
  bool _shutdown = false;
  bool _observerAdded = false;
  bool _listenersAttached = false;
  bool _cameraPausedByLifecycle = false;
  bool _syncing = false;
  bool _polling = false;

  bool get isBusy =>
      status.value == RtcCallStatus.preparing ||
      status.value == RtcCallStatus.connecting;

  /// Outgoing call is still ringing: the room was created by us and no remote
  /// participant has answered yet (no media, no accept signal, no roster
  /// entry). Leaving in this state calls `/rtc-meeting/cancel` so invitees
  /// stop ringing and the room is closed.
  bool get isRinging => !args.isJoin && !answered.value;

  /// Media kind announced by `/rtc-meeting/invite`: 1:1 calls follow
  /// [RtcCallArgs.video], group meetings are always video.
  bool get inviteVideo {
    final groupID = args.groupID;
    if (groupID != null && groupID.isNotEmpty) return true;
    return args.video;
  }

  bool get hasMediaPlane => status.value == RtcCallStatus.connected;

  bool get isSignallingOnly => status.value == RtcCallStatus.signallingOnly;

  bool get isEnded => status.value == RtcCallStatus.ended;

  bool get isError => status.value == RtcCallStatus.error;

  /// True when the signed-in user owns the meeting. Host-only actions
  /// (end-meeting/close, recording, layout, transfer, kick, muting others)
  /// are gated in the UI *and* here; the backend re-checks authoritative
  /// ownership on every call.
  bool get amIHost => isHost.value;

  /// Moderation requires both host rights and a live media plane.
  bool get canModerateParticipants => isHost.value && hasMediaPlane;

  List<RtcCallParticipant> get remoteParticipants =>
      participants.where((e) => !e.isLocal).toList(growable: false);

  RtcCallParticipant? get localParticipant {
    for (final participant in participants) {
      if (participant.isLocal) return participant;
    }
    return null;
  }

  int get participantCount => participants.length;

  bool get hasRemoteScreenShare => remoteScreenTrack.value != null;

  bool get hasAnyScreenShare =>
      localScreenTrack.value != null || remoteScreenTrack.value != null;

  String get title {
    final name = meeting.value?.meetingName ?? '';
    if (name.trim().isNotEmpty) return name;
    if (args.meetingName.trim().isNotEmpty) return args.meetingName;
    return '会议';
  }

  String get durationText => formatDuration(durationSeconds.value);

  /// Renders a track through the active media implementation. The page never
  /// imports LiveKit types.
  Widget buildVideoView(
    RtcTrackRef? track, {
    bool mirror = false,
    BoxFit fit = BoxFit.cover,
  }) =>
      _media.buildVideoView(track, mirror: mirror, fit: fit);

  String get myUserID {
    final provided = args.userID;
    if (provided != null && provided.isNotEmpty) return provided;
    try {
      return OpenIM.iMManager.userID;
    } catch (_) {
      return '';
    }
  }

  String get myName {
    final provided = args.userName;
    if (provided != null && provided.isNotEmpty) return provided;
    try {
      final nickname = OpenIM.iMManager.userInfo.nickname;
      if (nickname != null && nickname.isNotEmpty) return nickname;
      return OpenIM.iMManager.userID;
    } catch (_) {
      return myUserID.isEmpty ? '我' : myUserID;
    }
  }

  @override
  void onInit() {
    super.onInit();
    if (!_observerAdded) {
      WidgetsBinding.instance.addObserver(this);
      _observerAdded = true;
    }
    if (args.autoStart) {
      unawaited(start());
    }
  }

  Future<void> start() async {
    if (_started || _shutdown) return;
    _started = true;
    _attachSignalListener();
    _attachMediaListeners();
    await _activateAudioSession();

    status.value = RtcCallStatus.preparing;
    errorMessage.value = '';
    connectingMessage.value = '正在准备会议…';
    layout.value = args.groupID != null ? 9 : 1;

    try {
      var room = args.roomID?.trim() ?? '';
      if (room.isEmpty) {
        connectingMessage.value = '正在创建会议…';
        final created = await _api.createMeeting(
          meetingName: args.meetingName,
          hostUserID: myUserID,
        );
        meeting.value = created;
        room = created.roomID;
        isHost.value = true;
      } else {
        try {
          meeting.value = await _api.meetingInfo(room);
        } on RtcApiException catch (e) {
          Logger.print('RTC meeting info failed: $e');
        }
        meeting.value ??= RtcMeeting(
          roomID: room,
          meetingName: args.meetingName,
          hostUserID: '',
        );
        isHost.value = meeting.value?.hostUserID.isNotEmpty == true &&
            meeting.value?.hostUserID == myUserID;
      }
      roomID.value = room;
      _syncMedia();
      _rebuildParticipants();

      // The user cancelled while create/join was in flight. In create mode
      // the room now exists even though `leave()` ran with an empty roomID;
      // cancel it so the ringing room is not orphaned.
      if (_leaving) {
        if (!args.isJoin) {
          try {
            await _api.cancelMeeting(roomID: room);
          } catch (e) {
            Logger.print('RTC cancel after early leave failed: $e');
          }
        }
        return;
      }

      if (!args.isJoin && sendMeetingCard) {
        unawaited(_sendMeetingCard(room));
      }
      if (args.inviteeIDs.isNotEmpty) {
        unawaited(_inviteSilently(args.inviteeIDs));
      }

      await _joinAndConnect();
    } catch (e) {
      _fail(e);
    }
  }

  Future<void> _joinAndConnect() async {
    if (_leaving) return;
    status.value = RtcCallStatus.connecting;
    connectingMessage.value = '正在加入会议…';

    final access = await _api.joinMeeting(
      roomID: roomID.value,
      userID: myUserID,
    );
    if (_leaving) return;

    if (access == null) {
      // The backend returns `data: null` when no SFU is configured. Keep the
      // meeting usable as a signalling-only room and tell the user clearly.
      micOn.value = false;
      cameraOn.value = false;
      permissionWarning.value = '';
      status.value = RtcCallStatus.signallingOnly;
      _startTimer();
      _rebuildParticipants();
      _maybeStartParticipantsPoll();
      return;
    }

    sfuRole.value = access.role;
    isHost.value = isHost.value || access.isHost;
    connectingMessage.value = '正在连接媒体服务器…';

    final permissions = access.isViewer
        ? (microphone: false, camera: false)
        : await _permissionRequester(camera: args.video);
    final canPublish = !access.isViewer;
    micOn.value = canPublish && permissions.microphone;
    cameraOn.value = canPublish && args.video && permissions.camera;
    if (access.isViewer) {
      permissionWarning.value = '当前为观众角色，仅可观看和收听';
    } else if (!permissions.microphone) {
      permissionWarning.value = '未获得麦克风权限，已以静音状态加入会议';
    } else if (args.video && !permissions.camera) {
      permissionWarning.value = '未获得摄像头权限，已关闭摄像头';
    } else {
      permissionWarning.value = '';
    }

    await _media.connect(
      url: access.connectUrl,
      token: access.sfuToken,
      audio: micOn.value,
      video: cameraOn.value,
    );
    if (_leaving) return;

    status.value = RtcCallStatus.connected;
    errorMessage.value = '';
    _startTimer();
    _stopParticipantsPoll();
    _syncMedia();
  }

  Future<void> reconnect() async {
    if (_reconnecting || roomID.value.isEmpty || _leaving) return;
    _reconnecting = true;
    errorMessage.value = '';
    status.value = RtcCallStatus.connecting;
    connectingMessage.value = '正在重新连接…';
    _stopTimer();
    try {
      await _media.disconnect();
    } catch (e) {
      Logger.print('RTC media disconnect during reconnect: $e');
    }
    try {
      await _joinAndConnect();
    } catch (e) {
      _fail(e);
    } finally {
      _reconnecting = false;
    }
  }

  Future<void> retry() async {
    if (status.value != RtcCallStatus.error) return;
    if (roomID.value.isEmpty) {
      _started = false;
      await start();
    } else {
      await reconnect();
    }
  }

  Future<void> toggleMicrophone() async {
    if (!hasMediaPlane) {
      _toast('当前为纯信令模式，音视频不可用');
      return;
    }
    if (sfuRole.value == 'viewer') {
      _toast('当前为观众角色，无法发言');
      return;
    }
    final target = !micOn.value;
    try {
      await _media.setMicrophoneEnabled(target);
      micOn.value = target;
      _syncMedia();
    } catch (e) {
      _toast(_messageOf(e));
    }
  }

  Future<void> toggleCamera() async {
    if (!hasMediaPlane) {
      _toast('当前为纯信令模式，音视频不可用');
      return;
    }
    if (sfuRole.value == 'viewer') {
      _toast('当前为观众角色，无法开启摄像头');
      return;
    }
    final target = !cameraOn.value;
    if (target) {
      final permissions = await _permissionRequester(camera: true);
      if (!permissions.camera) {
        _toast('未获得摄像头权限');
        return;
      }
    }
    try {
      await _media.setCameraEnabled(target);
      cameraOn.value = target;
      _syncMedia();
    } catch (e) {
      _toast(_messageOf(e));
    }
  }

  Future<void> switchCamera() async {
    if (!hasMediaPlane || !cameraOn.value) {
      _toast('请先开启摄像头');
      return;
    }
    try {
      await _media.switchCamera();
    } catch (e) {
      _toast(_messageOf(e));
    }
  }

  Future<void> toggleScreenShare() async {
    if (!hasMediaPlane) {
      _toast('当前为纯信令模式，无法共享屏幕');
      return;
    }
    final target = !screenSharing.value;
    try {
      await _media.setScreenShareEnabled(target);
      screenSharing.value = target;
      _syncMedia();
    } catch (e) {
      _toast(_messageOf(e));
    }
  }

  Future<void> toggleRecording() async {
    if (!isHost.value) {
      _toast('仅主持人可以控制录制');
      return;
    }
    if (!hasMediaPlane) {
      _toast('媒体服务未连接，无法录制');
      return;
    }
    try {
      if (recording.value) {
        await _api.stopRecording(roomID.value);
        recording.value = false;
        meeting.value = meeting.value?.copyWith(clearRecord: true);
        _toast('已停止录制');
      } else {
        final recordID = await _api.startRecording(roomID.value);
        recording.value = true;
        meeting.value = meeting.value?.copyWith(recordID: recordID);
        _toast('已开始录制');
      }
    } catch (e) {
      _toast(_messageOf(e));
    }
  }

  /// Grid layout: 1 / 2 / 4 / 9 tiles. Mirrors the backend `layout` field.
  ///
  /// Host-only: the backend rejects non-host layout changes (10005), so the
  /// client side returns before mutating local state.
  Future<void> setLayout(int value) async {
    if (!const [1, 2, 4, 9].contains(value)) return;
    if (!isHost.value) {
      _toast('仅主持人可以切换布局');
      return;
    }
    layout.value = value;
    if (roomID.value.isEmpty) return;
    try {
      await _api.setLayout(roomID: roomID.value, layout: value);
    } catch (e) {
      _toast(_messageOf(e));
    }
  }

  Future<void> cycleLayout() async {
    const layouts = [1, 2, 4, 9];
    final index = layouts.indexOf(layout.value);
    await setLayout(layouts[(index + 1) % layouts.length]);
  }

  Future<void> inviteUsers(List<String> userIDs) async {
    final targets = userIDs
        .where((e) => e.isNotEmpty && e != myUserID)
        .toSet()
        .toList(growable: false);
    if (targets.isEmpty || roomID.value.isEmpty) return;
    try {
      await _api.inviteToMeeting(
        roomID: roomID.value,
        userIDs: targets,
        video: inviteVideo,
        groupID: args.groupID,
      );
      _toast('已发送会议邀请');
    } catch (e) {
      _toast(_messageOf(e));
    }
  }

  Future<void> muteParticipant(String userID, bool muted) async {
    if (userID == myUserID || roomID.value.isEmpty) return;
    if (!isHost.value) {
      _toast('仅主持人可以静音其他成员');
      return;
    }
    try {
      if (muted) {
        await _api.muteParticipant(roomID: roomID.value, userID: userID);
        _serverMuted.add(userID);
      } else {
        await _api.unmuteParticipant(roomID: roomID.value, userID: userID);
        _serverMuted.remove(userID);
      }
      _syncMedia();
    } catch (e) {
      _toast(_messageOf(e));
    }
  }

  Future<void> kickParticipant(String userID) async {
    if (userID == myUserID || roomID.value.isEmpty) return;
    if (!isHost.value) {
      _toast('仅主持人可以移除成员');
      return;
    }
    try {
      await _api.kickFromMeeting(roomID: roomID.value, userID: userID);
      _kicked.add(userID);
      _syncMedia();
      _toast('已移除该成员');
    } catch (e) {
      _toast(_messageOf(e));
    }
  }

  Future<void> transferHost(String userID) async {
    if (!isHost.value) {
      _toast('仅主持人可以转让主持人');
      return;
    }
    if (roomID.value.isEmpty || userID == myUserID) return;
    try {
      await _api.transferHost(
        roomID: roomID.value,
        oldHostUserID: myUserID,
        newHostUserID: userID,
      );
      isHost.value = false;
      _syncMedia();
      _toast('已转让主持人');
    } catch (e) {
      _toast(_messageOf(e));
    }
  }

  /// Leaves the meeting. Hosts can pass [endMeeting] to close the room for
  /// everyone (the backend validates ownership).
  ///
  /// For an outgoing call that is still ringing (no remote participant has
  /// answered), leave means cancel: `/rtc-meeting/cancel` rings out every
  /// invitee and closes the room instead of leaving an orphan that keeps
  /// ringing on callee devices.
  Future<void> leave({bool endMeeting = false}) async {
    if (_leaving) return;
    // Closing the room for everyone is host-only. A non-host asking for it is
    // downgraded to a plain leave (the backend still enforces ownership).
    final closeForEveryone = endMeeting && isHost.value;
    if (endMeeting && !isHost.value) {
      _toast('仅主持人可以结束会议');
    }
    _leaving = true;
    _stopTimer();
    _stopParticipantsPoll();
    _signallingRoster.clear();
    if (roomID.value.isNotEmpty) {
      try {
        if (closeForEveryone) {
          await _api.closeMeeting(roomID: roomID.value, userID: myUserID);
        } else if (isRinging) {
          await _api.cancelMeeting(roomID: roomID.value);
        } else {
          await _api.leaveMeeting(roomID: roomID.value, userID: myUserID);
        }
      } catch (e) {
        Logger.print('RTC leave failed: $e');
      }
    }
    try {
      await _media.disconnect();
    } catch (e) {
      Logger.print('RTC media disconnect failed: $e');
    }
    await _deactivateAudioSession();
    status.value = RtcCallStatus.ended;
    participants.clear();
  }

  /// Host-only shortcut for "close/end meeting for everyone". The page keeps
  /// the confirmation sheet host-only; this is the controller guard.
  Future<void> endMeetingForAll() async {
    if (!isHost.value) {
      _toast('仅主持人可以结束会议');
      return;
    }
    await leave(endMeeting: true);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.detached) {
      unawaited(leave());
      return;
    }
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive ||
        state == AppLifecycleState.hidden) {
      if (status.value == RtcCallStatus.connected && cameraOn.value) {
        _cameraPausedByLifecycle = true;
        unawaited(_setCameraSilently(false));
      }
      return;
    }
    if (state == AppLifecycleState.resumed && _cameraPausedByLifecycle) {
      _cameraPausedByLifecycle = false;
      unawaited(_setCameraSilently(true));
    }
  }

  Future<void> _setCameraSilently(bool enabled) async {
    if (!hasMediaPlane) return;
    try {
      await _media.setCameraEnabled(enabled);
      cameraOn.value = enabled;
      _syncMedia();
    } catch (e) {
      Logger.print('RTC lifecycle camera toggle failed: $e');
    }
  }

  @override
  void onClose() {
    unawaited(shutdown());
    super.onClose();
  }

  /// Releases media/audio resources. Safe to call multiple times; exposed so
  /// tests can tear the controller down without the GetX lifecycle.
  Future<void> shutdown() async {
    if (_shutdown) return;
    _shutdown = true;
    _stopTimer();
    _stopParticipantsPoll();
    if (_observerAdded) {
      WidgetsBinding.instance.removeObserver(this);
      _observerAdded = false;
    }
    _detachMediaListeners();
    _detachSignalListener();
    try {
      await _media.dispose();
    } catch (e) {
      Logger.print('RTC media dispose failed: $e');
    }
    await _deactivateAudioSession();
  }

  void _attachSignalListener() {
    if (_signalSub != null || _shutdown) return;
    Stream<RtcSignal>? stream = signalStream;
    if (stream == null) {
      try {
        stream = OpenIM.iMManager.rtcSignalStream;
      } catch (e) {
        Logger.print('RTC signal stream unavailable: $e');
        return;
      }
    }
    try {
      _signalSub = stream.listen(
        _onRtcSignal,
        onError: (Object e) => Logger.print('RTC signal stream error: $e'),
      );
    } catch (e) {
      Logger.print('RTC signal subscribe failed: $e');
    }
  }

  void _detachSignalListener() {
    final sub = _signalSub;
    _signalSub = null;
    if (sub != null) unawaited(sub.cancel());
  }

  /// Call-control surface for the outgoing page:
  /// - accept (2) marks the call answered (signalling-only deployments);
  /// - group `rtc_rejected` tips surface as a transient note, never ending the
  ///   call;
  /// - reject (3) or cancel (5) for our room ends the call locally and asks
  ///   the page to dismiss.
  void _onRtcSignal(RtcSignal signal) {
    if (_shutdown || _leaving || status.value == RtcCallStatus.ended) return;
    final room = roomID.value;
    if (room.isEmpty || signal.roomID != room) return;
    final self = myUserID;
    if (self.isNotEmpty && signal.fromUserID == self) return;
    if (signal.isAccept) {
      _onPeerAccepted(signal.fromUserID);
      return;
    }
    if (signal.isRejectedTip) {
      _onRejectedTip(signal);
      return;
    }
    if (signal.isReject) {
      // A group invitee declining must not tear down a call that somebody
      // else already answered; it only stops a still-ringing outgoing call.
      if (!isRinging) return;
      _endFromPeer('对方已拒绝');
      // The backend reject handler only notifies the host; close the room
      // here so it does not linger (and other invitees stop ringing).
      _cancelRingingRoom();
    } else if (signal.isCancel) {
      _endFromPeer('对方已取消');
    }
  }

  void _onPeerAccepted(String userID) {
    if (userID.isNotEmpty) _mergeSignallingRoster([userID]);
    _markAnswered();
  }

  /// Group-meeting note: one invitee declined, the call continues.
  void _onRejectedTip(RtcSignal signal) {
    final payload = signal.dataJson;
    final raw = signal.fromUserID.isNotEmpty
        ? signal.fromUserID
        : '${payload['userID'] ?? ''}';
    final name = raw.isEmpty ? '成员' : _displayName(raw, '');
    rejectedTip.value = '$name 拒绝了邀请';
    _toast(rejectedTip.value);
  }

  void _markAnswered() {
    _stopParticipantsPoll();
    if (answered.value) return;
    answered.value = true;
  }

  void _cancelRingingRoom() {
    final room = roomID.value;
    if (room.isEmpty) return;
    unawaited(() async {
      try {
        await _api.cancelMeeting(roomID: room);
      } catch (e) {
        Logger.print('RTC cancel after reject failed: $e');
      }
    }());
  }

  void _endFromPeer(String message) {
    if (_shutdown || _leaving || status.value == RtcCallStatus.ended) return;
    _leaving = true;
    _stopTimer();
    _stopParticipantsPoll();
    _signallingRoster.clear();
    peerEndReason.value = message;
    status.value = RtcCallStatus.ended;
    participants.clear();
    dismissRequested.value = true;
    _toast(message);
    unawaited(() async {
      try {
        await _media.disconnect();
      } catch (e) {
        Logger.print('RTC peer-ended media disconnect failed: $e');
      }
      await _deactivateAudioSession();
    }());
  }

  void _attachMediaListeners() {
    if (_listenersAttached) return;
    _listenersAttached = true;
    _media.participants.addListener(_syncMedia);
    _media.localParticipant.addListener(_syncMedia);
    _media.connectionState.addListener(_onMediaConnection);
  }

  void _detachMediaListeners() {
    if (!_listenersAttached) return;
    _listenersAttached = false;
    _media.participants.removeListener(_syncMedia);
    _media.localParticipant.removeListener(_syncMedia);
    _media.connectionState.removeListener(_onMediaConnection);
  }

  void _onMediaConnection() {
    if (_leaving || _shutdown) return;
    final state = _media.connectionState.value;
    if (state == RtcConnectionState.reconnecting &&
        status.value == RtcCallStatus.connected) {
      status.value = RtcCallStatus.reconnecting;
    } else if (state == RtcConnectionState.connected &&
        (status.value == RtcCallStatus.reconnecting ||
            status.value == RtcCallStatus.connecting)) {
      status.value = RtcCallStatus.connected;
    } else if (state == RtcConnectionState.disconnected &&
        status.value == RtcCallStatus.connected) {
      errorMessage.value = '媒体连接已断开';
      status.value = RtcCallStatus.error;
    }
  }

  void _syncMedia() {
    if (_syncing) return;
    _syncing = true;
    try {
      final localMedia = _media.localParticipant.value;
      final remoteMedia = _media.participants.value;
      if (remoteMedia.isNotEmpty) _markAnswered();
      final list = <RtcCallParticipant>[
        RtcCallParticipant(
          userID: myUserID,
          name: myName,
          cameraTrack: localMedia?.cameraTrack,
          screenTrack: localMedia?.screenTrack,
          isCameraOn: cameraOn.value && localMedia?.cameraTrack != null,
          isMicOn: micOn.value,
          isSpeaking: localMedia?.isSpeaking ?? false,
          isLocal: true,
          isHost: isHost.value,
        ),
      ];

      final hostUserID = meeting.value?.hostUserID ?? '';
      for (final media in remoteMedia) {
        if (_kicked.contains(media.identity)) continue;
        final name = _displayName(media.identity, media.name);
        list.add(
          RtcCallParticipant(
            userID: media.identity,
            name: name,
            cameraTrack: media.cameraTrack,
            screenTrack: media.screenTrack,
            isCameraOn: media.cameraEnabled,
            isMicOn: media.micEnabled && !_serverMuted.contains(media.identity),
            isSpeaking: media.isSpeaking,
            isHost: hostUserID.isNotEmpty && media.identity == hostUserID,
          ),
        );
      }
      // Signalling-only rooms have no SFU media rows: append the roster
      // entries learned from the participants endpoint / accept signals.
      if (remoteMedia.isEmpty) _appendSignallingRoster(list, hostUserID);
      participants.assignAll(list);

      localVideoTrack.value = localMedia?.cameraTrack;
      localScreenTrack.value = localMedia?.screenTrack;
      remoteScreenTrack.value = _firstRemoteScreenTrack(remoteMedia);
      _resolveMissingProfiles(remoteMedia);
    } finally {
      _syncing = false;
    }
  }

  RtcTrackRef? _firstRemoteScreenTrack(List<RtcParticipantMedia> media) {
    for (final participant in media) {
      if (participant.screenTrack != null) return participant.screenTrack;
    }
    return null;
  }

  String _displayName(String identity, String mediaName) {
    if (identity == myUserID) return myName;
    final profile = _profiles[identity];
    if (profile != null && profile.isNotEmpty) return profile;
    if (mediaName.isNotEmpty && mediaName != identity) return mediaName;
    return identity.isEmpty ? '成员' : identity;
  }

  void _resolveMissingProfiles(List<RtcParticipantMedia> media) {
    _resolveProfiles(media.map((e) => e.identity));
  }

  void _resolveProfiles(Iterable<String> ids) {
    final resolver = _profileResolver;
    if (resolver == null) return;
    final missing = ids
        .where((id) =>
            id.isNotEmpty &&
            id != myUserID &&
            !_profiles.containsKey(id) &&
            !_profileAttempts.contains(id))
        .toSet();
    if (missing.isEmpty) return;
    _profileAttempts.addAll(missing);
    unawaited(() async {
      try {
        final resolved = await resolver(missing);
        if (resolved.isEmpty) return;
        _profiles.addAll(resolved);
        _syncMedia();
      } catch (e) {
        Logger.print('RTC profile resolution failed: $e');
      }
    }());
  }

  void _rebuildParticipants() {
    // Without media (signalling-only / pre-connect) the list still needs the
    // local row so the participant sheet is never empty; roster entries from
    // participants polling are appended when known.
    if (_media.localParticipant.value == null &&
        _media.participants.value.isEmpty) {
      final list = <RtcCallParticipant>[
        RtcCallParticipant(
          userID: myUserID,
          name: myName,
          isLocal: true,
          isMicOn: micOn.value,
          isCameraOn: cameraOn.value,
          isHost: isHost.value,
        ),
      ];
      _appendSignallingRoster(list, meeting.value?.hostUserID ?? '');
      participants.assignAll(list);
      return;
    }
    _syncMedia();
  }

  void _appendSignallingRoster(
    List<RtcCallParticipant> list,
    String hostUserID,
  ) {
    for (final id in _signallingRoster) {
      if (id.isEmpty || id == myUserID || _kicked.contains(id)) continue;
      var present = false;
      for (final participant in list) {
        if (participant.userID == id) {
          present = true;
          break;
        }
      }
      if (present) continue;
      list.add(
        RtcCallParticipant(
          userID: id,
          name: _displayName(id, ''),
          isHost: hostUserID.isNotEmpty && id == hostUserID,
        ),
      );
    }
  }

  // ─── Signalling-only answered detection ───
  //
  // No SFU media means no participant events: the durable room roster is the
  // only source of truth. Poll it while the outgoing call rings; stop as soon
  // as the call is answered (1004 type=2, roster entry, media) or ends.

  void _maybeStartParticipantsPoll() {
    if (_shutdown || _leaving || args.isJoin) return;
    if (participantsPollInterval <= Duration.zero) return;
    if (!isSignallingOnly || !isRinging || roomID.value.isEmpty) return;
    _pollTimer ??= Timer.periodic(participantsPollInterval, (_) {
      unawaited(_pollParticipants());
    });
  }

  Future<void> _pollParticipants() async {
    if (_shutdown || _leaving || !isRinging || roomID.value.isEmpty) {
      _stopParticipantsPoll();
      return;
    }
    if (_polling) return;
    _polling = true;
    try {
      final ids = await _api.meetingParticipants(roomID.value);
      if (_shutdown || _leaving) return;
      final remote = ids
          .where((id) => id.isNotEmpty && id != myUserID)
          .toList(growable: false);
      if (remote.isEmpty) return;
      _mergeSignallingRoster(remote);
      _markAnswered();
    } catch (e) {
      Logger.print('RTC participants poll failed: $e');
    } finally {
      _polling = false;
    }
  }

  void _mergeSignallingRoster(Iterable<String> ids) {
    var changed = false;
    for (final id in ids) {
      if (id.isEmpty || id == myUserID) continue;
      if (_signallingRoster.add(id)) changed = true;
    }
    if (!changed) return;
    _rebuildParticipants();
    _resolveProfiles(_signallingRoster);
  }

  void _stopParticipantsPoll() {
    _pollTimer?.cancel();
    _pollTimer = null;
  }

  Future<void> _inviteSilently(List<String> userIDs) async {
    if (roomID.value.isEmpty) return;
    try {
      await _api.inviteToMeeting(
        roomID: roomID.value,
        userIDs: userIDs,
        video: inviteVideo,
        groupID: args.groupID,
      );
    } catch (e) {
      Logger.print('RTC auto-invite failed: $e');
    }
  }

  /// Posts a clickable meeting card to the originating 1:1 chat or group.
  /// The card is the fallback entry point when the recipient's app is not
  /// running; live invites are delivered by [_inviteSilently] through
  /// `/rtc-meeting/invite` and surfaced by the SDK RTC signal listener.
  Future<void> _sendMeetingCard(String room) async {
    final groupID = args.groupID;
    final hasGroup = groupID != null && groupID.isNotEmpty;
    final peerUserID =
        !hasGroup && args.inviteeIDs.length == 1 ? args.inviteeIDs.first : null;
    if (!hasGroup && peerUserID == null) return;

    String? faceURL;
    try {
      faceURL = OpenIM.iMManager.userInfo.faceURL;
    } catch (_) {}

    final name = args.meetingName.isNotEmpty ? args.meetingName : title;
    try {
      final message =
          await OpenIM.iMManager.messageManager.createMeetingMessage(
        inviterUserID: myUserID,
        inviterNickname: myName,
        inviterFaceURL: faceURL,
        subject: name,
        id: room,
        start: DateTime.now().millisecondsSinceEpoch ~/ 1000,
        duration: 3600,
      );
      await OpenIM.iMManager.messageManager.sendMessage(
        message: message,
        userID: peerUserID,
        groupID: hasGroup ? groupID : null,
        offlinePushInfo: OfflinePushInfo(
          title: '会议邀请',
          desc: '$myName 邀请你加入$name',
        ),
      );
    } catch (e) {
      Logger.print('RTC meeting card failed: $e');
    }
  }

  void _fail(Object e) {
    _stopTimer();
    _stopParticipantsPoll();
    errorMessage.value = _messageOf(e);
    status.value = RtcCallStatus.error;
  }

  String _messageOf(Object e) {
    if (e is RtcApiException) {
      if (e.isSfuUnavailable) {
        final detail = e.message.isEmpty ? '' : '（${e.message}）';
        return '媒体服务未配置或不可用$detail，无法建立音视频连接';
      }
      return e.message.isNotEmpty ? e.message : '请求失败（${e.code}）';
    }
    if (e is RtcMediaException) return e.message;
    return e.toString();
  }

  void _startTimer() {
    _timer?.cancel();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      durationSeconds.value++;
    });
  }

  void _stopTimer() {
    _timer?.cancel();
    _timer = null;
  }

  Future<void> _activateAudioSession() async {
    if (!_supportsCommunicationAudioSession) return;
    try {
      final session = await AudioSession.instance;
      await session.configure(const AudioSessionConfiguration.speech());
      await session.setActive(true);
    } catch (e) {
      // Web/desktop may not implement audio_session; LiveKit handles it.
      Logger.print('RTC audio session activate failed: $e');
    }
  }

  Future<void> _deactivateAudioSession() async {
    if (!_supportsCommunicationAudioSession) return;
    try {
      final session = await AudioSession.instance;
      await session.setActive(false);
    } catch (_) {}
  }

  /// Communication audio-session tuning is a mobile concern; desktop/web
  /// (and flutter_tester) rely on the media SDK / OS defaults.
  bool get _supportsCommunicationAudioSession {
    if (!manageAudioSession) return false;
    if (kIsWeb) return false;
    return defaultTargetPlatform == TargetPlatform.android ||
        defaultTargetPlatform == TargetPlatform.iOS;
  }

  void _toast(String message) {
    if (message.isEmpty) return;
    try {
      // `showToast` is async and asserts when the overlay is not mounted
      // (unit tests / early bootstrap). Swallow that failure: the state
      // change has already been applied.
      unawaited(
        IMViews.showToast(message).catchError((Object _) => null),
      );
    } catch (e) {
      Logger.print('RTC toast unavailable: $e');
    }
  }

  static Future<({bool microphone, bool camera})> _requestDevicePermissions({
    required bool camera,
  }) async {
    if (kIsWeb) {
      // Browsers prompt on getUserMedia; permission_handler has no reliable
      // pre-flight on web.
      return (microphone: true, camera: true);
    }
    var microphone = false;
    var cameraGranted = !camera;
    try {
      final micStatus = await Permission.microphone.request();
      microphone = micStatus.isGranted || micStatus.isLimited;
    } catch (e) {
      Logger.print('RTC microphone permission failed: $e');
    }
    if (camera) {
      try {
        final cameraStatus = await Permission.camera.request();
        cameraGranted = cameraStatus.isGranted || cameraStatus.isLimited;
      } catch (e) {
        Logger.print('RTC camera permission failed: $e');
      }
    }
    return (microphone: microphone, camera: cameraGranted);
  }

  static String formatDuration(int seconds) {
    final safe = seconds < 0 ? 0 : seconds;
    final hours = safe ~/ 3600;
    final minutes = (safe % 3600) ~/ 60;
    final secs = safe % 60;
    final mm = minutes.toString().padLeft(2, '0');
    final ss = secs.toString().padLeft(2, '0');
    if (hours > 0) return '$hours:$mm:$ss';
    return '$mm:$ss';
  }
}
