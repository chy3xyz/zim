import 'package:flutter/material.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zimapp/pages/rtc/incoming/rtc_incoming_call.dart';
import 'package:zimapp/pages/rtc/incoming/rtc_incoming_page.dart';
import 'package:zimapp/pages/rtc/incoming/rtc_incoming_service.dart';
import 'package:zimapp/pages/rtc/incoming/rtc_ringer.dart';
import 'package:zimapp/pages/rtc/rtc_api.dart';
import 'package:zim_sdk/zim_sdk.dart';

import 'fake_rtc_services.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  RtcSignal invite(
    String roomID, {
    String fromUserID = 'u2',
    String data = '{"video":true}',
  }) =>
      RtcSignal(
        roomID: roomID,
        signalType: RtcSignalType.invite,
        fromUserID: fromUserID,
        data: data,
        event: 'rtc_invite',
      );

  ({
    RtcIncomingCallService service,
    FakeRtcApiClient api,
    SilentRtcCallRinger ringer,
    List<RtcIncomingCall> shown,
    List<RtcIncomingCall> opened,
    List<int> dismissed,
  }) buildService({
    Duration timeout = const Duration(seconds: 45),
    String route = '/home',
  }) {
    final api = FakeRtcApiClient()
      ..meetingInfoResult = const RtcMeeting(
        roomID: 'room-1',
        meetingName: 'Team call',
        hostUserID: 'u2',
      );
    final ringer = SilentRtcCallRinger();
    final shown = <RtcIncomingCall>[];
    final opened = <RtcIncomingCall>[];
    final dismissed = <int>[];
    final service = RtcIncomingCallService(
      api: api,
      profileResolver: (userID) async =>
          (name: 'Bob', faceURL: 'https://example.test/bob.png'),
      ringer: ringer,
      timeout: timeout,
      showOverlay: shown.add,
      openCall: opened.add,
      dismissOverlay: () => dismissed.add(1),
      canShowOverlay: () => true,
      selfUserID: () => 'u1',
      currentRoute: () => route,
    );
    addTearDown(service.onClose);
    return (
      service: service,
      api: api,
      ringer: ringer,
      shown: shown,
      opened: opened,
      dismissed: dismissed,
    );
  }

  group('incoming call controller', () {
    test('invite resolves caller profile and accept joins + opens the call',
        () async {
      final ctx = buildService();
      await ctx.service.handleSignal(
        invite('room-1', data: '{"video":false}'),
      );

      expect(ctx.shown, hasLength(1));
      expect(ctx.service.current.value, isNotNull);
      expect(ctx.service.current.value!.callerName, 'Bob');
      expect(ctx.service.current.value!.callerFaceURL,
          'https://example.test/bob.png');
      expect(ctx.service.current.value!.video, isFalse);
      expect(ctx.ringer.startCalls, 1);

      await ctx.service.accept();

      expect(ctx.api.acceptCalls, 1);
      expect(ctx.api.acceptVideoCalls, [false]);
      expect(ctx.api.joinCalls, 1);
      expect(ctx.opened, hasLength(1));
      expect(ctx.opened.single.roomID, 'room-1');
      expect(ctx.opened.single.video, isFalse);
      expect(ctx.service.current.value, isNull);
      expect(ctx.ringer.stopCalls, 1);
    });

    test('group invite carries groupID into the call and the reject', () async {
      final ctx = buildService();
      await ctx.service.handleSignal(
        invite('room-1', data: '{"video":true,"groupID":"g_1"}'),
      );

      expect(ctx.service.current.value!.groupID, 'g_1');

      await ctx.service.accept();
      expect(ctx.opened.single.groupID, 'g_1');

      final reject = buildService();
      await reject.service.handleSignal(
        invite('room-1', data: '{"video":true,"groupID":"g_1"}'),
      );
      await reject.service.reject();
      expect(reject.api.rejectCalls, 1);
      expect(reject.api.rejectGroupIDs, ['g_1']);
    });

    test('reject calls /rtc-meeting/reject and dismisses the overlay',
        () async {
      final ctx = buildService();
      await ctx.service.handleSignal(invite('room-1'));

      await ctx.service.reject();

      expect(ctx.api.rejectCalls, 1);
      expect(ctx.api.rejectGroupIDs, [null]);
      expect(ctx.dismissed, hasLength(1));
      expect(ctx.service.current.value, isNull);
    });

    test('caller cancel dismisses without calling reject', () async {
      final ctx = buildService();
      await ctx.service.handleSignal(invite('room-1'));

      await ctx.service.handleSignal(
        const RtcSignal(
          roomID: 'room-1',
          signalType: RtcSignalType.cancel,
          fromUserID: 'u2',
          data: '',
          event: 'rtc_cancel',
        ),
      );

      expect(ctx.api.rejectCalls, 0);
      expect(ctx.dismissed, hasLength(1));
      expect(ctx.service.current.value, isNull);
    });

    test('state-event invite (2001 notification shape) also rings', () async {
      final ctx = buildService();
      await ctx.service.handleSignal(
        const RtcSignal(
          roomID: 'room-1',
          signalType: RtcSignalType.state,
          fromUserID: 'u2',
          data: '{"event":"rtc_invite","roomID":"room-1"}',
        ),
      );

      expect(ctx.shown, hasLength(1));
      expect(ctx.service.current.value!.roomID, 'room-1');
    });

    test('duplicate invites for the same room ring once', () async {
      final ctx = buildService();
      await ctx.service.handleSignal(invite('room-1'));
      await ctx.service.handleSignal(invite('room-1'));

      expect(ctx.shown, hasLength(1));
      expect(ctx.api.infoCalls, 1);
      expect(ctx.service.current.value!.roomID, 'room-1');
    });

    test('timeout auto-rejects the call', () async {
      final ctx = buildService(timeout: const Duration(milliseconds: 20));
      await ctx.service.handleSignal(invite('room-1'));

      await Future<void>.delayed(const Duration(milliseconds: 80));

      expect(ctx.api.rejectCalls, 1);
      expect(ctx.service.current.value, isNull);
      expect(ctx.dismissed, hasLength(1));
    });

    test('ignores invites while already on the call page or from self',
        () async {
      final inCall = buildService(route: '/rtc_call');
      await inCall.service.handleSignal(invite('room-1'));
      expect(inCall.shown, isEmpty);

      final self = buildService();
      await self.service.handleSignal(invite('room-2', fromUserID: 'u1'));
      expect(self.shown, isEmpty);
    });
  });

  group('incoming call overlay', () {
    Future<void> setSurface(WidgetTester tester) async {
      tester.view.physicalSize = const Size(375, 812);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
    }

    Widget wrap(RtcIncomingCallService service) => ScreenUtilInit(
          designSize: const Size(375, 812),
          builder: (context, child) => MaterialApp(
            home: RtcIncomingPage(service: service),
          ),
        );

    testWidgets('renders voice indicator and accept button joins the call',
        (tester) async {
      await setSurface(tester);
      final ctx = buildService();
      await ctx.service.handleSignal(invite('room-1', data: '{"video":false}'));

      await tester.pumpWidget(wrap(ctx.service));
      await tester.pump();

      expect(find.text('Bob'), findsOneWidget);
      expect(find.text('语音通话邀请'), findsOneWidget);
      expect(find.text('接听'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('rtc-incoming-accept')));
      await tester.pump();

      expect(ctx.api.joinCalls, 1);
      expect(ctx.opened.single.roomID, 'room-1');
      expect(ctx.opened.single.video, isFalse);
    });

    testWidgets('reject button calls reject and dismisses', (tester) async {
      await setSurface(tester);
      final ctx = buildService();
      await ctx.service.handleSignal(invite('room-1'));

      await tester.pumpWidget(wrap(ctx.service));
      await tester.pump();

      expect(find.text('视频通话邀请'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('rtc-incoming-reject')));
      await tester.pump();

      expect(ctx.api.rejectCalls, 1);
      expect(ctx.service.current.value, isNull);
      expect(ctx.dismissed, hasLength(1));
    });

    testWidgets('caller cancel removes the overlay from the UI',
        (tester) async {
      await setSurface(tester);
      final ctx = buildService();
      await ctx.service.handleSignal(invite('room-1'));

      await tester.pumpWidget(wrap(ctx.service));
      await tester.pump();
      expect(find.text('Bob'), findsOneWidget);

      await ctx.service.handleSignal(
        const RtcSignal(
          roomID: 'room-1',
          signalType: RtcSignalType.cancel,
          fromUserID: 'u2',
          data: '',
          event: 'rtc_cancel',
        ),
      );
      await tester.pump();

      expect(find.text('Bob'), findsNothing);
      expect(ctx.service.current.value, isNull);
    });

    testWidgets('timeout hides the ring and rejects on the backend',
        (tester) async {
      await setSurface(tester);
      final ctx = buildService(timeout: const Duration(seconds: 2));
      await ctx.service.handleSignal(invite('room-1'));

      await tester.pumpWidget(wrap(ctx.service));
      await tester.pump();
      expect(find.text('Bob'), findsOneWidget);

      await tester.pump(const Duration(seconds: 3));
      await tester.pump();

      expect(ctx.api.rejectCalls, 1);
      expect(find.text('Bob'), findsNothing);
    });
  });
}
