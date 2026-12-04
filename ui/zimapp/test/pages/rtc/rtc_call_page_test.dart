import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openim/pages/rtc/rtc_api.dart';
import 'package:openim/pages/rtc/rtc_call_args.dart';
import 'package:openim/pages/rtc/rtc_call_logic.dart';
import 'package:openim/pages/rtc/rtc_call_page.dart';
import 'package:openim/pages/rtc/rtc_media_service.dart';
import 'package:zim_sdk/zim_sdk.dart' show RtcSignal, RtcSignalType;

import 'fake_rtc_services.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<void> setSurface(WidgetTester tester) async {
    tester.view.physicalSize = const Size(375, 812);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
  }

  Widget wrap(RtcCallLogic logic) => ScreenUtilInit(
        designSize: const Size(375, 812),
        builder: (context, child) => MaterialApp(
          home: RtcCallPage(logic: logic),
        ),
      );

  testWidgets('loading state shows progress and the room id', (tester) async {
    await setSurface(tester);
    final logic = buildTestLogic();
    logic.status.value = RtcCallStatus.connecting;
    logic.connectingMessage.value = '正在连接媒体服务器…';
    logic.roomID.value = 'room_loading';

    await tester.pumpWidget(wrap(logic));

    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(find.text('正在连接媒体服务器…'), findsWidgets);
    expect(find.text('房间号 room_loading'), findsOneWidget);
    expect(find.text('取消'), findsOneWidget);

    await logic.shutdown();
  });

  testWidgets('error state explains the SFU misconfiguration', (tester) async {
    await setSurface(tester);
    final logic = buildTestLogic();
    logic.status.value = RtcCallStatus.error;
    logic.errorMessage.value =
        '媒体服务未配置或不可用（SFU media plane is not configured），无法建立音视频连接';

    await tester.pumpWidget(wrap(logic));

    expect(find.text('无法加入会议'), findsOneWidget);
    expect(find.textContaining('媒体服务未配置'), findsOneWidget);
    expect(find.textContaining('config.yaml'), findsOneWidget);
    expect(find.text('重试'), findsOneWidget);
    expect(find.text('退出'), findsOneWidget);

    await logic.shutdown();
  });

  testWidgets('signalling-only state shows the clear media-unavailable notice',
      (tester) async {
    await setSurface(tester);
    final logic = buildTestLogic();
    logic.status.value = RtcCallStatus.signallingOnly;
    logic.roomID.value = 'room_signal';
    logic.participants.addAll([
      const RtcCallParticipant(
        userID: 'u1',
        name: 'Alice',
        isLocal: true,
        isMicOn: false,
      ),
    ]);

    await tester.pumpWidget(wrap(logic));

    expect(find.text('纯信令会议'), findsOneWidget);
    expect(find.textContaining('未配置 SFU 媒体服务器'), findsOneWidget);
    expect(find.textContaining('config.yaml'), findsOneWidget);
    expect(find.text('房间号 room_signal'), findsOneWidget);
    expect(find.text('查看成员'), findsOneWidget);

    await logic.shutdown();
  });

  testWidgets('connected state renders remote tiles, PiP and controls',
      (tester) async {
    await setSurface(tester);
    final api = FakeRtcApiClient();
    final media = FakeRtcMediaService();
    final logic = buildTestLogic(api: api, media: media);
    await logic.start();
    seedFakeMedia(media, remoteCount: 2);

    await tester.pumpWidget(wrap(logic));
    await tester.pump();

    expect(find.text('User 2'), findsOneWidget);
    expect(find.text('User 3'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('video-remote-camera-0')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('video-local-camera')), findsOneWidget);
    expect(find.text('静音'), findsOneWidget);
    expect(find.text('邀请'), findsOneWidget);
    expect(find.text('成员(3)'), findsOneWidget);
    expect(find.text('布局'), findsOneWidget);

    await tester.tap(find.text('静音'));
    await tester.pump();
    expect(media.micValues.last, isFalse);
    expect(find.text('取消静音'), findsOneWidget);

    await logic.leave();
    await logic.shutdown();
  });

  testWidgets('permission warning is visible while connected', (tester) async {
    await setSurface(tester);
    final logic = buildTestLogic();
    logic.status.value = RtcCallStatus.connected;
    logic.permissionWarning.value = '未获得摄像头权限，已关闭摄像头';

    await tester.pumpWidget(wrap(logic));
    await tester.pump();

    expect(find.textContaining('未获得摄像头权限'), findsOneWidget);
    expect(find.text('等待其他成员加入…'), findsOneWidget);

    await logic.shutdown();
  });

  testWidgets('screen share takes over the stage', (tester) async {
    await setSurface(tester);
    final api = FakeRtcApiClient();
    final media = FakeRtcMediaService();
    final logic = buildTestLogic(api: api, media: media);
    await logic.start();
    media.setRemote(const [
      RtcParticipantMedia(
        identity: 'u2',
        name: 'Bob',
        cameraEnabled: true,
        cameraTrack: FakeTrackRef('remote-camera'),
        screenTrack: FakeTrackRef('remote-screen'),
      ),
    ]);

    await tester.pumpWidget(wrap(logic));
    await tester.pump();

    expect(find.text('Bob 正在共享屏幕'), findsOneWidget);
    expect(find.byKey(const ValueKey('video-remote-screen')), findsOneWidget);

    await logic.leave();
    await logic.shutdown();
  });

  testWidgets('peer reject closes the outgoing call page', (tester) async {
    await setSurface(tester);
    final signals = StreamController<RtcSignal>.broadcast();
    addTearDown(signals.close);
    final logic = buildTestLogic(signalStream: signals.stream);
    await logic.start();

    await tester.pumpWidget(
      ScreenUtilInit(
        designSize: const Size(375, 812),
        builder: (context, child) => MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: TextButton(
                  key: const ValueKey('open-call'),
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => RtcCallPage(logic: logic),
                    ),
                  ),
                  child: const Text('打开通话'),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.byKey(const ValueKey('open-call')));
    await tester.pumpAndSettle();
    expect(find.byType(RtcCallPage), findsOneWidget);

    signals.add(
      const RtcSignal(
        roomID: 'room_created',
        signalType: RtcSignalType.reject,
        fromUserID: 'u2',
        data: '{"video":true}',
        event: 'rtc_reject',
      ),
    );
    await tester.pump();
    await tester.pumpAndSettle();

    expect(find.byType(RtcCallPage), findsNothing);
    expect(find.text('打开通话'), findsOneWidget);

    await logic.shutdown();
  });

  testWidgets('group reject tip banner is rendered in the call page',
      (tester) async {
    await setSurface(tester);
    final logic = buildTestLogic();
    logic.status.value = RtcCallStatus.signallingOnly;
    logic.roomID.value = 'room_signal';
    logic.rejectedTip.value = 'u3 拒绝了邀请';

    await tester.pumpWidget(wrap(logic));

    expect(find.text('u3 拒绝了邀请'), findsOneWidget);

    await logic.shutdown();
  });

  RtcCallLogic nonHostLogic(FakeRtcApiClient api, FakeRtcMediaService media) {
    api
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
    return buildTestLogic(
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
  }

  testWidgets('non-host host-only controls are disabled with tooltips',
      (tester) async {
    await setSurface(tester);
    final api = FakeRtcApiClient();
    final media = FakeRtcMediaService();
    final logic = nonHostLogic(api, media);
    await logic.start();
    seedFakeMedia(media, remoteCount: 1);

    await tester.pumpWidget(wrap(logic));
    await tester.pump();

    expect(logic.isHost.value, isFalse);
    expect(find.byTooltip('仅主持人可以切换布局'), findsOneWidget);
    expect(find.byTooltip('仅主持人可以控制录制'), findsOneWidget);

    // Tapping the disabled controls must not reach the API (ensureVisible:
    // the control bar scrolls horizontally at this surface size).
    await tester.ensureVisible(find.text('布局'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('布局'));
    await tester.pump();
    await tester.ensureVisible(find.text('录制'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('录制'));
    await tester.pump();
    expect(api.layoutCalls, isEmpty);
    expect(api.recordStartCalls, 0);

    await logic.leave();
    await logic.shutdown();
  });

  testWidgets('host can open the layout sheet and start recording',
      (tester) async {
    await setSurface(tester);
    final api = FakeRtcApiClient();
    final media = FakeRtcMediaService();
    final logic = buildTestLogic(api: api, media: media);
    await logic.start();
    seedFakeMedia(media, remoteCount: 1);

    await tester.pumpWidget(wrap(logic));
    await tester.pump();

    expect(find.byTooltip('仅主持人可以切换布局'), findsNothing);
    expect(find.byTooltip('仅主持人可以控制录制'), findsNothing);

    await tester.ensureVisible(find.text('布局'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('布局'));
    await tester.pumpAndSettle();
    expect(find.text('画面布局'), findsOneWidget);
    await tester.tap(find.text('九宫格'));
    await tester.pumpAndSettle();
    expect(api.layoutCalls, [9]);

    await tester.ensureVisible(find.text('录制'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('录制'));
    await tester.pump();
    expect(api.recordStartCalls, 1);

    await logic.leave();
    await logic.shutdown();
  });

  testWidgets('non-host participant sheet hides moderation and explains why',
      (tester) async {
    await setSurface(tester);
    final api = FakeRtcApiClient();
    final media = FakeRtcMediaService();
    final logic = nonHostLogic(api, media);
    await logic.start();
    seedFakeMedia(media, remoteCount: 1);
    await tester.pump();

    await tester.pumpWidget(wrap(logic));
    await tester.pump();

    await tester.ensureVisible(find.text('成员(2)'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('成员(2)'));
    await tester.pumpAndSettle();

    expect(find.text('仅主持人可管理'), findsOneWidget);
    expect(find.text('静音/移除'), findsNothing);
    expect(find.byTooltip('仅主持人可以静音或移除成员'), findsOneWidget);

    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();
    await logic.leave();
    await logic.shutdown();
  });
}
