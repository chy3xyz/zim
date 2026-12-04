import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:openim/pages/rtc/rtc_api.dart';
import 'package:openim/pages/rtc/rtc_call_args.dart';
import 'package:openim/pages/rtc/rtc_call_logic.dart';
import 'package:openim/pages/rtc/rtc_media_service.dart';
import 'package:zim_sdk/zim_sdk.dart' show RtcSignal;

class FakeTrackRef extends RtcTrackRef {
  const FakeTrackRef(this.name);

  final String name;

  @override
  String get id => name;
}

class FakeRtcApiClient implements RtcApiClient {
  String createdRoomID = 'room_created';
  RtcMeeting? meetingInfoResult;
  RtcSfuAccess? joinAccess = const RtcSfuAccess(
    roomID: 'room_created',
    sfuToken: 'sfu-token',
    sfuUrl: 'wss://sfu.example.com',
    role: 'host',
  );
  Object? createError;
  Object? joinError;
  Object? infoError;

  int createCalls = 0;
  int joinCalls = 0;
  int leaveCalls = 0;
  int rejectCalls = 0;
  int acceptCalls = 0;
  int cancelCalls = 0;
  int closeCalls = 0;
  int listCalls = 0;
  int infoCalls = 0;
  int participantCalls = 0;
  final inviteCalls = <List<String>>[];
  final inviteVideoCalls = <bool>[];
  final inviteGroupIDs = <String?>[];
  final rejectGroupIDs = <String?>[];
  final acceptVideoCalls = <bool?>[];
  final cancelRoomIDs = <String>[];
  final kickCalls = <String>[];
  final muteCalls = <String>[];
  final unmuteCalls = <String>[];
  final layoutCalls = <int>[];
  final transferCalls = <String>[];
  int recordStartCalls = 0;
  int recordStopCalls = 0;
  String? recordId;
  final signalCalls = <String>[];

  /// Roster returned by [meetingParticipants] (`/rtc-meeting/participants`).
  List<String> participantsResult = const [];
  Object? participantsError;

  String? lastCreateName;
  String? lastCreateHost;

  /// When set, [createMeeting] waits for this before returning. Used to
  /// exercise cancelling while room creation is still in flight.
  Completer<void>? createGate;

  @override
  Future<RtcMeeting> createMeeting({
    required String meetingName,
    required String hostUserID,
    String? roomID,
  }) async {
    createCalls++;
    lastCreateName = meetingName;
    lastCreateHost = hostUserID;
    final gate = createGate;
    if (gate != null) await gate.future;
    if (createError != null) throw createError!;
    return RtcMeeting(
      roomID: roomID ?? createdRoomID,
      meetingName: meetingName,
      hostUserID: hostUserID,
    );
  }

  @override
  Future<RtcSfuAccess?> joinMeeting({
    required String roomID,
    required String userID,
  }) async {
    joinCalls++;
    if (joinError != null) throw joinError!;
    return joinAccess;
  }

  @override
  Future<RtcMeeting?> meetingInfo(String roomID) async {
    infoCalls++;
    if (infoError != null) throw infoError!;
    return meetingInfoResult;
  }

  @override
  Future<List<RtcMeeting>> listMeetings() async {
    listCalls++;
    return const [];
  }

  @override
  Future<void> leaveMeeting({
    required String roomID,
    required String userID,
  }) async {
    leaveCalls++;
  }

  @override
  Future<void> rejectMeeting({
    required String roomID,
    required String userID,
    String? groupID,
  }) async {
    rejectCalls++;
    rejectGroupIDs.add(groupID);
  }

  @override
  Future<void> acceptMeeting({
    required String roomID,
    required String userID,
    bool? video,
  }) async {
    acceptCalls++;
    acceptVideoCalls.add(video);
  }

  @override
  Future<List<String>> meetingParticipants(String roomID) async {
    participantCalls++;
    if (participantsError != null) throw participantsError!;
    return participantsResult;
  }

  @override
  Future<void> cancelMeeting({required String roomID}) async {
    cancelCalls++;
    cancelRoomIDs.add(roomID);
  }

  @override
  Future<void> closeMeeting({
    required String roomID,
    required String userID,
  }) async {
    closeCalls++;
  }

  @override
  Future<void> inviteToMeeting({
    required String roomID,
    required List<String> userIDs,
    required bool video,
    String? groupID,
  }) async {
    inviteCalls.add(userIDs);
    inviteVideoCalls.add(video);
    inviteGroupIDs.add(groupID);
  }

  @override
  Future<void> kickFromMeeting({
    required String roomID,
    required String userID,
  }) async {
    kickCalls.add(userID);
  }

  @override
  Future<void> muteParticipant({
    required String roomID,
    required String userID,
  }) async {
    muteCalls.add(userID);
  }

  @override
  Future<void> unmuteParticipant({
    required String roomID,
    required String userID,
  }) async {
    unmuteCalls.add(userID);
  }

  @override
  Future<void> setVideoOn({
    required String roomID,
    required String userID,
  }) async {}

  @override
  Future<void> setVideoOff({
    required String roomID,
    required String userID,
  }) async {}

  @override
  Future<void> transferHost({
    required String roomID,
    required String oldHostUserID,
    required String newHostUserID,
  }) async {
    transferCalls.add(newHostUserID);
  }

  @override
  Future<void> setLayout({
    required String roomID,
    required int layout,
  }) async {
    layoutCalls.add(layout);
  }

  @override
  Future<String?> startRecording(String roomID) async {
    recordStartCalls++;
    return recordId;
  }

  @override
  Future<void> stopRecording(String roomID) async {
    recordStopCalls++;
  }

  @override
  Future<void> sendSignal({
    required String roomID,
    required String userID,
    required String signal,
  }) async {
    signalCalls.add(signal);
  }
}

class FakeRtcMediaService implements RtcMediaService {
  final ValueNotifier<RtcConnectionState> state =
      ValueNotifier(RtcConnectionState.idle);
  final ValueNotifier<List<RtcParticipantMedia>> remote =
      ValueNotifier(const []);
  final ValueNotifier<RtcParticipantMedia?> local = ValueNotifier(null);

  Object? connectError;
  int connectCalls = 0;
  int disconnectCalls = 0;
  int disposeCalls = 0;
  int switchCameraCalls = 0;
  final micValues = <bool>[];
  final cameraValues = <bool>[];
  final screenValues = <bool>[];
  String? lastUrl;
  String? lastToken;
  bool lastAudio = false;
  bool lastVideo = false;
  bool disposed = false;

  @override
  ValueListenable<RtcConnectionState> get connectionState => state;

  @override
  ValueListenable<List<RtcParticipantMedia>> get participants => remote;

  @override
  ValueListenable<RtcParticipantMedia?> get localParticipant => local;

  @override
  Widget buildVideoView(
    RtcTrackRef? track, {
    bool mirror = false,
    BoxFit fit = BoxFit.cover,
  }) {
    if (track == null) return const SizedBox.shrink();
    return Container(
      key: ValueKey('video-${track.id}'),
      color: Colors.blueGrey,
      child: Center(
        child: Text(
          track.id,
          style: const TextStyle(color: Colors.white, fontSize: 8),
        ),
      ),
    );
  }

  @override
  Future<void> connect({
    required String url,
    required String token,
    required bool audio,
    required bool video,
  }) async {
    connectCalls++;
    lastUrl = url;
    lastToken = token;
    lastAudio = audio;
    lastVideo = video;
    if (connectError != null) {
      state.value = RtcConnectionState.failed;
      throw connectError!;
    }
    state.value = RtcConnectionState.connected;
  }

  @override
  Future<void> disconnect() async {
    disconnectCalls++;
    state.value = RtcConnectionState.disconnected;
  }

  @override
  Future<void> setMicrophoneEnabled(bool enabled) async {
    micValues.add(enabled);
  }

  @override
  Future<void> setCameraEnabled(bool enabled) async {
    cameraValues.add(enabled);
  }

  @override
  Future<void> switchCamera() async {
    switchCameraCalls++;
  }

  @override
  Future<void> setScreenShareEnabled(bool enabled) async {
    screenValues.add(enabled);
  }

  @override
  Future<void> dispose() async {
    disposeCalls++;
    if (disposed) return;
    disposed = true;
    state.dispose();
    remote.dispose();
    local.dispose();
  }

  void setRemote(List<RtcParticipantMedia> participants) {
    remote.value = participants;
  }

  void setLocal(RtcParticipantMedia participant) {
    local.value = participant;
  }
}

RtcCallLogic buildTestLogic({
  RtcCallArgs? args,
  FakeRtcApiClient? api,
  FakeRtcMediaService? media,
  RtcProfileResolver? profileResolver,
  Stream<RtcSignal>? signalStream,
  Duration participantsPollInterval = const Duration(seconds: 3),
}) {
  final apiClient = api ?? FakeRtcApiClient();
  final mediaService = media ?? FakeRtcMediaService();
  return RtcCallLogic(
    args: args ??
        const RtcCallArgs(
          meetingName: '测试会议',
          video: true,
          userID: 'u1',
          userName: 'Alice',
          autoStart: false,
        ),
    api: apiClient,
    media: mediaService,
    profileResolver: profileResolver ?? (_) async => const {},
    permissionRequester: ({required camera}) async =>
        (microphone: true, camera: true),
    manageAudioSession: false,
    sendMeetingCard: false,
    signalStream: signalStream,
    participantsPollInterval: participantsPollInterval,
  );
}

/// Populates the fake media plane with a local camera and [count] remotes.
void seedFakeMedia(
  FakeRtcMediaService media, {
  int remoteCount = 1,
  bool localCamera = true,
}) {
  media.setLocal(
    RtcParticipantMedia(
      identity: 'u1',
      name: 'Alice',
      isLocal: true,
      cameraEnabled: localCamera,
      cameraTrack: localCamera ? const FakeTrackRef('local-camera') : null,
      screenTrack: null,
    ),
  );
  media.setRemote([
    for (var i = 0; i < remoteCount; i++)
      RtcParticipantMedia(
        identity: 'u${i + 2}',
        name: 'User ${i + 2}',
        cameraEnabled: true,
        cameraTrack: FakeTrackRef('remote-camera-$i'),
        micEnabled: i.isEven,
      ),
  ]);
}
