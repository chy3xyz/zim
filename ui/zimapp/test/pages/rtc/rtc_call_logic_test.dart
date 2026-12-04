import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:openim/pages/rtc/rtc_api.dart';
import 'package:openim/pages/rtc/rtc_call_args.dart';
import 'package:openim/pages/rtc/rtc_call_logic.dart';
import 'package:openim/pages/rtc/rtc_media_service.dart';
import 'package:openim_common/openim_common.dart';
import 'package:zim_sdk/zim_sdk.dart' show RtcSignal, RtcSignalType;

import 'fake_rtc_services.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('creates, invites, joins and connects the media plane', () async {
    final api = FakeRtcApiClient()..createdRoomID = 'room_a';
    final media = FakeRtcMediaService();
    final logic = buildTestLogic(
      api: api,
      media: media,
      args: const RtcCallArgs(
        meetingName: '测试会议',
        video: true,
        userID: 'u1',
        userName: 'Alice',
        inviteeIDs: ['u2'],
        autoStart: false,
      ),
    );

    await logic.start();

    expect(api.createCalls, 1);
    expect(api.lastCreateName, '测试会议');
    expect(api.lastCreateHost, 'u1');
    expect(api.inviteCalls, [
      ['u2'],
    ]);
    expect(api.inviteVideoCalls, [isTrue]);
    expect(api.joinCalls, 1);
    expect(media.connectCalls, 1);
    expect(media.lastUrl, 'wss://sfu.example.com');
    expect(media.lastToken, 'sfu-token');
    expect(media.lastAudio, isTrue);
    expect(media.lastVideo, isTrue);
    expect(logic.status.value, RtcCallStatus.connected);
    expect(logic.isHost.value, isTrue);
    expect(logic.roomID.value, 'room_a');
    expect(logic.micOn.value, isTrue);
    expect(logic.cameraOn.value, isTrue);
    expect(logic.participantCount, 1);

    await logic.shutdown();
  });

  test('invite action posts /rtc-meeting/invite for the callee ring', () async {
    final api = FakeRtcApiClient()..createdRoomID = 'room_invite';
    final logic = buildTestLogic(api: api);
    await logic.start();

    await logic.inviteUsers(['u1', 'u2', 'u2', '']);

    expect(api.inviteCalls.last, ['u2']);
    expect(api.inviteVideoCalls.last, isTrue);
    await logic.shutdown();
  });

  test('voice 1:1 invites carry video:false, group meetings force video:true',
      () async {
    final voiceApi = FakeRtcApiClient()..createdRoomID = 'room_voice';
    final voice = buildTestLogic(
      api: voiceApi,
      args: const RtcCallArgs(
        meetingName: 'Bob',
        video: false,
        userID: 'u1',
        userName: 'Alice',
        inviteeIDs: ['u2'],
        autoStart: false,
      ),
    );
    await voice.start();

    expect(voiceApi.inviteVideoCalls, [false]);
    expect(voiceApi.inviteGroupIDs, [null]);
    expect(voice.isRinging, isTrue);
    await voice.shutdown();

    final groupApi = FakeRtcApiClient()..createdRoomID = 'room_group';
    final group = buildTestLogic(
      api: groupApi,
      args: const RtcCallArgs(
        meetingName: 'Team',
        video: false,
        groupID: 'g1',
        userID: 'u1',
        userName: 'Alice',
        inviteeIDs: ['u2', 'u3'],
        autoStart: false,
      ),
    );
    await group.start();

    expect(groupApi.inviteVideoCalls, [true]);
    expect(groupApi.inviteGroupIDs, ['g1']);
    await group.shutdown();
  });

  test('joining an existing meeting does not create one and respects host role',
      () async {
    final api = FakeRtcApiClient()
      ..meetingInfoResult = const RtcMeeting(
        roomID: 'room_b',
        meetingName: 'Standup',
        hostUserID: 'u9',
      )
      ..joinAccess = const RtcSfuAccess(
        roomID: 'room_b',
        sfuToken: 't',
        sfuUrl: 'wss://sfu',
        role: 'participant',
      );
    final media = FakeRtcMediaService();
    final logic = buildTestLogic(
      api: api,
      media: media,
      args: const RtcCallArgs(
        roomID: 'room_b',
        meetingName: 'fallback',
        userID: 'u1',
        userName: 'Alice',
        autoStart: false,
      ),
    );

    await logic.start();

    expect(api.createCalls, 0);
    expect(logic.status.value, RtcCallStatus.connected);
    expect(logic.isHost.value, isFalse);
    expect(logic.title, 'Standup');
    expect(logic.roomID.value, 'room_b');

    await logic.shutdown();
  });

  test('viewer role joins receive-only and https SFU urls are normalized',
      () async {
    final api = FakeRtcApiClient()
      ..joinAccess = const RtcSfuAccess(
        roomID: 'room_v',
        sfuToken: 't',
        sfuUrl: 'https://sfu.example.com',
        role: 'viewer',
      );
    final media = FakeRtcMediaService();
    final logic = buildTestLogic(api: api, media: media);

    await logic.start();

    expect(logic.status.value, RtcCallStatus.connected);
    expect(logic.sfuRole.value, 'viewer');
    expect(logic.micOn.value, isFalse);
    expect(logic.cameraOn.value, isFalse);
    expect(media.lastUrl, 'wss://sfu.example.com');
    expect(media.lastAudio, isFalse);
    expect(media.lastVideo, isFalse);

    await logic.shutdown();
  });

  test('signalling-only deployment keeps the room usable', () async {
    final api = FakeRtcApiClient()..joinAccess = null;
    final media = FakeRtcMediaService();
    final logic = buildTestLogic(api: api, media: media);

    await logic.start();

    expect(logic.status.value, RtcCallStatus.signallingOnly);
    expect(media.connectCalls, 0);
    expect(logic.roomID.value, isNotEmpty);
    expect(logic.participants, hasLength(1));
    expect(logic.participants.single.isLocal, isTrue);
    expect(logic.micOn.value, isFalse);
    expect(logic.cameraOn.value, isFalse);

    await logic.shutdown();
  });

  test('SFU 503 is surfaced as a readable media-plane error', () async {
    final api = FakeRtcApiClient()
      ..joinError =
          const RtcApiException(503, 'SFU media plane is not configured');
    final media = FakeRtcMediaService();
    final logic = buildTestLogic(api: api, media: media);

    await logic.start();

    expect(logic.status.value, RtcCallStatus.error);
    expect(logic.errorMessage.value, contains('媒体服务'));
    expect(logic.errorMessage.value, contains('SFU media plane'));
    expect(media.connectCalls, 0);

    await logic.shutdown();
  });

  test('reconnect obtains a fresh token after a join failure', () async {
    final api = FakeRtcApiClient()
      ..joinError = const RtcApiException(503, 'not configured');
    final media = FakeRtcMediaService();
    final logic = buildTestLogic(api: api, media: media);

    await logic.start();
    expect(logic.status.value, RtcCallStatus.error);

    api.joinError = null;
    await logic.reconnect();

    expect(api.joinCalls, 2);
    expect(media.connectCalls, 1);
    expect(logic.status.value, RtcCallStatus.connected);

    await logic.shutdown();
  });

  test('microphone, camera and screen share delegate to the media service',
      () async {
    final api = FakeRtcApiClient();
    final media = FakeRtcMediaService();
    final logic = buildTestLogic(api: api, media: media);
    await logic.start();

    await logic.toggleMicrophone();
    expect(media.micValues.last, isFalse);
    expect(logic.micOn.value, isFalse);

    await logic.toggleCamera();
    expect(media.cameraValues.last, isFalse);
    expect(logic.cameraOn.value, isFalse);

    await logic.toggleScreenShare();
    expect(media.screenValues.last, isTrue);
    expect(logic.screenSharing.value, isTrue);

    await logic.shutdown();
  });

  test('remote participants are resolved and can be muted by the host',
      () async {
    final api = FakeRtcApiClient();
    final media = FakeRtcMediaService();
    final logic = buildTestLogic(
      api: api,
      media: media,
      profileResolver: (ids) async => {
        for (final id in ids) id: 'Bob',
      },
    );
    await logic.start();

    media.setRemote(const [
      RtcParticipantMedia(
        identity: 'u2',
        name: 'u2',
        micEnabled: true,
        cameraEnabled: true,
      ),
    ]);
    await pumpEventQueue();

    expect(logic.remoteParticipants, hasLength(1));
    expect(logic.remoteParticipants.single.name, 'Bob');
    expect(logic.remoteParticipants.single.isMicOn, isTrue);

    await logic.muteParticipant('u2', true);
    expect(api.muteCalls, ['u2']);
    expect(logic.remoteParticipants.single.isMicOn, isFalse);

    await logic.muteParticipant('u2', false);
    expect(api.unmuteCalls, ['u2']);

    await logic.shutdown();
  });

  test('host kick removes the participant from the roster', () async {
    final api = FakeRtcApiClient();
    final media = FakeRtcMediaService();
    final logic = buildTestLogic(api: api, media: media);
    await logic.start();
    media.setRemote(const [
      RtcParticipantMedia(identity: 'u2', name: 'u2'),
    ]);
    await pumpEventQueue();
    expect(logic.remoteParticipants, hasLength(1));

    await logic.kickParticipant('u2');

    expect(api.kickCalls, ['u2']);
    expect(logic.remoteParticipants, isEmpty);

    await logic.shutdown();
  });

  test('leaving a ringing outgoing call cancels it instead of leaving',
      () async {
    final api = FakeRtcApiClient();
    final media = FakeRtcMediaService();
    final logic = buildTestLogic(api: api, media: media);
    await logic.start();

    expect(logic.isRinging, isTrue);
    await logic.leave();

    expect(api.cancelCalls, 1);
    expect(api.cancelRoomIDs, ['room_created']);
    expect(api.leaveCalls, 0);
    expect(api.closeCalls, 0);
    expect(media.disconnectCalls, 1);
    expect(logic.status.value, RtcCallStatus.ended);

    await logic.shutdown();
  });

  test('cancel while the room is being created closes the orphan room',
      () async {
    final api = FakeRtcApiClient()..createGate = Completer<void>();
    final logic = buildTestLogic(api: api);

    final starting = logic.start();
    await pumpEventQueue();
    expect(api.createCalls, 1);
    expect(logic.roomID.value, isEmpty);

    final leaving = logic.leave();
    api.createGate!.complete();
    await starting;
    await leaving;

    expect(api.cancelCalls, 1);
    expect(api.cancelRoomIDs, ['room_created']);
    expect(logic.status.value, RtcCallStatus.ended);

    await logic.shutdown();
  });

  test('leaving after someone answered uses leave, not cancel', () async {
    final api = FakeRtcApiClient();
    final media = FakeRtcMediaService();
    final logic = buildTestLogic(api: api, media: media);
    await logic.start();

    media.setRemote(const [
      RtcParticipantMedia(identity: 'u2', name: 'Bob', micEnabled: true),
    ]);
    await pumpEventQueue();
    expect(logic.isRinging, isFalse);

    await logic.leave();

    expect(api.cancelCalls, 0);
    expect(api.leaveCalls, 1);
    expect(media.disconnectCalls, 1);

    await logic.shutdown();
  });

  test('reject signal dismisses the outgoing call with a toast reason',
      () async {
    final api = FakeRtcApiClient();
    final media = FakeRtcMediaService();
    final signals = StreamController<RtcSignal>.broadcast();
    addTearDown(signals.close);
    final logic = buildTestLogic(
      api: api,
      media: media,
      signalStream: signals.stream,
    );
    await logic.start();

    signals.add(
      const RtcSignal(
        roomID: 'room_created',
        signalType: RtcSignalType.reject,
        fromUserID: 'u2',
        data: '{"video":true,"meetingName":"测试会议"}',
        event: 'rtc_reject',
      ),
    );
    await pumpEventQueue();

    expect(logic.dismissRequested.value, isTrue);
    expect(logic.peerEndReason.value, '对方已拒绝');
    expect(logic.status.value, RtcCallStatus.ended);
    expect(media.disconnectCalls, 1);
    expect(api.cancelCalls, 1);
    expect(api.cancelRoomIDs, ['room_created']);
    expect(api.leaveCalls, 0);

    await logic.shutdown();
  });

  test('reject after someone answered does not end the call', () async {
    final api = FakeRtcApiClient();
    final media = FakeRtcMediaService();
    final signals = StreamController<RtcSignal>.broadcast();
    addTearDown(signals.close);
    final logic = buildTestLogic(
      api: api,
      media: media,
      signalStream: signals.stream,
    );
    await logic.start();
    media.setRemote(const [
      RtcParticipantMedia(identity: 'u2', name: 'Bob', micEnabled: true),
    ]);
    await pumpEventQueue();

    signals.add(
      const RtcSignal(
        roomID: 'room_created',
        signalType: RtcSignalType.reject,
        fromUserID: 'u3',
        data: '{"video":true}',
        event: 'rtc_reject',
      ),
    );
    await pumpEventQueue();

    expect(logic.dismissRequested.value, isFalse);
    expect(logic.status.value, RtcCallStatus.connected);
    expect(api.cancelCalls, 0);

    await logic.shutdown();
  });

  test('cancel signal dismisses the outgoing call', () async {
    final api = FakeRtcApiClient();
    final media = FakeRtcMediaService();
    final signals = StreamController<RtcSignal>.broadcast();
    addTearDown(signals.close);
    final logic = buildTestLogic(
      api: api,
      media: media,
      signalStream: signals.stream,
    );
    await logic.start();

    signals.add(
      const RtcSignal(
        roomID: 'room_created',
        signalType: RtcSignalType.cancel,
        fromUserID: 'u2',
        data: '{"video":false}',
        event: 'rtc_cancel',
      ),
    );
    await pumpEventQueue();

    expect(logic.dismissRequested.value, isTrue);
    expect(logic.peerEndReason.value, '对方已取消');
    expect(logic.status.value, RtcCallStatus.ended);

    await logic.shutdown();
  });

  test('signals for other rooms or from self are ignored', () async {
    final signals = StreamController<RtcSignal>.broadcast();
    addTearDown(signals.close);
    final logic = buildTestLogic(signalStream: signals.stream);
    await logic.start();

    signals.add(
      const RtcSignal(
        roomID: 'room_other',
        signalType: RtcSignalType.reject,
        fromUserID: 'u2',
        data: '',
        event: 'rtc_reject',
      ),
    );
    signals.add(
      const RtcSignal(
        roomID: 'room_created',
        signalType: RtcSignalType.cancel,
        fromUserID: 'u1',
        data: '',
        event: 'rtc_cancel',
      ),
    );
    await pumpEventQueue();

    expect(logic.dismissRequested.value, isFalse);
    expect(logic.status.value, RtcCallStatus.connected);

    await logic.shutdown();
  });

  test('accept signal (1004 type=2) marks the outgoing call answered',
      () async {
    final api = FakeRtcApiClient();
    final media = FakeRtcMediaService();
    final signals = StreamController<RtcSignal>.broadcast();
    addTearDown(signals.close);
    final logic = buildTestLogic(
      api: api,
      media: media,
      signalStream: signals.stream,
    );
    await logic.start();

    expect(logic.isRinging, isTrue);
    expect(logic.answered.value, isFalse);

    signals.add(
      const RtcSignal(
        roomID: 'room_created',
        signalType: RtcSignalType.accept,
        fromUserID: 'u2',
        data: '{"video":true}',
        event: 'rtc_accept',
      ),
    );
    await pumpEventQueue();

    expect(logic.answered.value, isTrue);
    expect(logic.isRinging, isFalse);
    // Signalling-only roster surfaces the answerer without SFU media.
    expect(
      logic.participants.map((e) => e.userID),
      contains('u2'),
    );

    await logic.leave();
    expect(api.leaveCalls, 1);
    expect(api.cancelCalls, 0);
    expect(logic.status.value, RtcCallStatus.ended);

    await logic.shutdown();
  });

  test('signalling-only outgoing call polls the roster to detect an answer',
      () async {
    final api = FakeRtcApiClient()..joinAccess = null;
    final media = FakeRtcMediaService();
    final logic = buildTestLogic(
      api: api,
      media: media,
      participantsPollInterval: const Duration(milliseconds: 20),
    );

    await logic.start();
    expect(logic.status.value, RtcCallStatus.signallingOnly);
    expect(logic.isRinging, isTrue);

    // Empty roster: still ringing.
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(logic.isRinging, isTrue);
    expect(api.participantCalls, greaterThanOrEqualTo(1));

    // The callee joined (accept/join writes the durable roster row).
    api.participantsResult = const ['u1', 'u2'];
    await Future<void>.delayed(const Duration(milliseconds: 60));

    expect(logic.answered.value, isTrue);
    expect(logic.isRinging, isFalse);
    expect(
      logic.participants.map((e) => e.userID),
      contains('u2'),
    );

    // Polling stopped: no further roster calls once answered.
    await pumpEventQueue();
    final callsAfterAnswer = api.participantCalls;
    await Future<void>.delayed(const Duration(milliseconds: 80));
    expect(api.participantCalls, callsAfterAnswer);

    await logic.shutdown();
  });

  test('roster polling stops when the ringing call is cancelled', () async {
    final api = FakeRtcApiClient()..joinAccess = null;
    final logic = buildTestLogic(
      api: api,
      participantsPollInterval: const Duration(milliseconds: 20),
    );
    await logic.start();
    expect(logic.isRinging, isTrue);

    await logic.leave();
    await pumpEventQueue();
    final callsAfterLeave = api.participantCalls;
    await Future<void>.delayed(const Duration(milliseconds: 80));

    expect(api.cancelCalls, 1);
    expect(api.participantCalls, callsAfterLeave);

    await logic.shutdown();
  });

  test('group rtc_rejected tip shows without ending the call', () async {
    final api = FakeRtcApiClient();
    final media = FakeRtcMediaService();
    final signals = StreamController<RtcSignal>.broadcast();
    addTearDown(signals.close);
    final logic = buildTestLogic(
      api: api,
      media: media,
      signalStream: signals.stream,
    );
    await logic.start();
    media.setRemote(const [
      RtcParticipantMedia(identity: 'u2', name: 'Bob', micEnabled: true),
    ]);
    await pumpEventQueue();
    expect(logic.isRinging, isFalse);

    signals.add(
      const RtcSignal(
        roomID: 'room_created',
        signalType: RtcSignalType.state,
        fromUserID: 'u3',
        data: '{"event":"rtc_rejected","roomID":"room_created",'
            '"userID":"u3","meetingName":"Team call"}',
        event: 'rtc_rejected',
      ),
    );
    await pumpEventQueue();

    expect(logic.rejectedTip.value, contains('u3'));
    expect(logic.rejectedTip.value, contains('拒绝'));
    expect(logic.dismissRequested.value, isFalse);
    expect(logic.status.value, RtcCallStatus.connected);
    expect(api.cancelCalls, 0);

    await logic.shutdown();
  });

  test('endMeeting calls close and is persisted for the host', () async {
    final api = FakeRtcApiClient();
    final media = FakeRtcMediaService();
    final logic = buildTestLogic(api: api, media: media);
    await logic.start();

    await logic.leave(endMeeting: true);

    expect(api.closeCalls, 1);
    expect(api.leaveCalls, 0);

    await logic.shutdown();
  });

  test('layout cycles through the supported grids and persists it', () async {
    final api = FakeRtcApiClient();
    final media = FakeRtcMediaService();
    final logic = buildTestLogic(api: api, media: media);
    await logic.start();
    expect(logic.layout.value, 1);

    await logic.cycleLayout();
    expect(logic.layout.value, 2);
    await logic.cycleLayout();
    expect(logic.layout.value, 4);
    await logic.cycleLayout();
    expect(logic.layout.value, 9);
    await logic.cycleLayout();
    expect(logic.layout.value, 1);
    expect(api.layoutCalls, [2, 4, 9, 1]);

    await logic.setLayout(5);
    expect(logic.layout.value, 1);
    expect(api.layoutCalls, [2, 4, 9, 1]);

    await logic.shutdown();
  });

  test('host transfer succeeds and immediately drops host-only controls',
      () async {
    final api = FakeRtcApiClient();
    final media = FakeRtcMediaService();
    final logic = buildTestLogic(api: api, media: media);
    await logic.start();
    expect(logic.amIHost, isTrue);

    await logic.transferHost('u2');
    expect(api.transferCalls, ['u2']);
    expect(logic.isHost.value, isFalse);

    await logic.setLayout(4);
    expect(logic.layout.value, 1);
    expect(api.layoutCalls, isEmpty);

    await logic.shutdown();
  });

  test('non-host cannot close, record, change layout, transfer or moderate',
      () async {
    final api = FakeRtcApiClient()
      ..meetingInfoResult = const RtcMeeting(
        roomID: 'room_nh',
        meetingName: 'Standup',
        hostUserID: 'u9',
      )
      ..joinAccess = const RtcSfuAccess(
        roomID: 'room_nh',
        sfuToken: 't',
        sfuUrl: 'wss://sfu',
        role: 'participant',
      );
    final media = FakeRtcMediaService();
    final logic = buildTestLogic(
      api: api,
      media: media,
      args: const RtcCallArgs(
        roomID: 'room_nh',
        meetingName: 'Standup',
        video: true,
        userID: 'u1',
        userName: 'Alice',
        autoStart: false,
      ),
    );
    await logic.start();

    expect(logic.amIHost, isFalse);
    expect(logic.hasMediaPlane, isTrue);
    // Media moderation is only exposed to hosts.
    expect(logic.canModerateParticipants, isFalse);

    await logic.setLayout(4);
    await logic.cycleLayout();
    expect(logic.layout.value, 1);
    expect(api.layoutCalls, isEmpty);

    await logic.muteParticipant('u2', true);
    expect(api.muteCalls, isEmpty);

    await logic.kickParticipant('u2');
    expect(api.kickCalls, isEmpty);

    await logic.transferHost('u2');
    expect(api.transferCalls, isEmpty);

    await logic.toggleRecording();
    expect(api.recordStartCalls, 0);
    expect(api.recordStopCalls, 0);

    // A rogue "close" shortcut is a no-op: the user stays in the meeting and
    // can then leave with the normal button.
    await logic.endMeetingForAll();
    expect(api.closeCalls, 0);
    expect(api.leaveCalls, 0);
    expect(logic.status.value, RtcCallStatus.connected);

    // Even an explicit endMeeting request degrades to a plain leave.
    await logic.leave(endMeeting: true);
    expect(api.closeCalls, 0);
    expect(api.leaveCalls, 1);
    expect(logic.status.value, RtcCallStatus.ended);

    await logic.shutdown();
  });

  test('duration formatting', () {
    expect(RtcCallLogic.formatDuration(0), '00:00');
    expect(RtcCallLogic.formatDuration(5), '00:05');
    expect(RtcCallLogic.formatDuration(65), '01:05');
    expect(RtcCallLogic.formatDuration(3725), '1:02:05');
  });
}
