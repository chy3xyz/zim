import 'package:flutter_test/flutter_test.dart';
import 'package:openim/pages/rtc/rtc_api.dart';
import 'package:openim/pages/rtc/rtc_call_args.dart';
import 'package:openim/pages/rtc/rtc_call_logic.dart';
import 'package:openim/pages/rtc/rtc_media_service.dart';
import 'package:openim_common/openim_common.dart';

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

  test('leave and host close call the right endpoints', () async {
    final api = FakeRtcApiClient();
    final media = FakeRtcMediaService();
    final logic = buildTestLogic(api: api, media: media);
    await logic.start();

    await logic.leave();
    expect(api.leaveCalls, 1);
    expect(api.closeCalls, 0);
    expect(media.disconnectCalls, 1);
    expect(logic.status.value, RtcCallStatus.ended);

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

  test('duration formatting', () {
    expect(RtcCallLogic.formatDuration(0), '00:00');
    expect(RtcCallLogic.formatDuration(5), '00:05');
    expect(RtcCallLogic.formatDuration(65), '01:05');
    expect(RtcCallLogic.formatDuration(3725), '1:02:05');
  });
}
