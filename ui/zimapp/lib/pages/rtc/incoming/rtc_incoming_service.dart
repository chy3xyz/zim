import 'dart:async';

import 'package:get/get.dart';
import 'package:openim/routes/app_pages.dart';
import 'package:openim_common/openim_common.dart';
import 'package:zim_sdk/zim_sdk.dart';

import '../rtc_api.dart';
import '../rtc_call_args.dart';
import 'rtc_incoming_call.dart';
import 'rtc_ringer.dart';

/// Resolves a caller profile for the ring overlay.
typedef RtcIncomingProfile = ({String name, String? faceURL});
typedef RtcIncomingProfileResolver = Future<RtcIncomingProfile> Function(
  String userID,
);
typedef RtcIncomingCallShower = void Function(RtcIncomingCall call);
typedef RtcIncomingCallDismisser = void Function();
typedef RtcIncomingCallOpener = void Function(RtcIncomingCall call);

/// Global incoming-call coordinator.
///
/// Registered once in `InitBinding`, it listens to the SDK RTC signal stream
/// and shows a full-screen ring overlay for `rtc_invite` signals. The overlay
/// is a named route (`AppRoutes.rtcIncoming`) so it sits above whatever page
/// the user is on while the app is alive. If the Flutter navigator is not
/// available (app terminated / no UI yet) the invite is ignored and the
/// meeting card pushed by the caller remains the fallback entry point.
class RtcIncomingCallService extends GetxService {
  RtcIncomingCallService({
    RtcApiClient? api,
    RtcIncomingProfileResolver? profileResolver,
    RtcCallRinger? ringer,
    this.timeout = const Duration(seconds: 45),
    RtcIncomingCallShower? showOverlay,
    RtcIncomingCallDismisser? dismissOverlay,
    RtcIncomingCallOpener? openCall,
    bool Function()? canShowOverlay,
    String Function()? selfUserID,
    String? Function()? currentRoute,
  })  : _api = api ?? const HttpRtcApiClient(),
        _profileResolver = profileResolver ?? _defaultProfileResolver,
        _ringer = ringer ?? SystemRtcCallRinger(),
        _showOverlay = showOverlay ?? _defaultShowOverlay,
        _dismissOverlay = dismissOverlay ?? _defaultDismissOverlay,
        _openCall = openCall ?? _defaultOpenCall,
        _canShowOverlay = canShowOverlay ?? _defaultCanShowOverlay,
        _selfUserID = selfUserID ?? _defaultSelfUserID,
        _currentRoute = currentRoute ?? _defaultCurrentRoute;

  final RtcApiClient _api;
  final RtcIncomingProfileResolver _profileResolver;
  final RtcCallRinger _ringer;
  final RtcIncomingCallShower _showOverlay;
  final RtcIncomingCallDismisser _dismissOverlay;
  final RtcIncomingCallOpener _openCall;
  final bool Function() _canShowOverlay;
  final String Function() _selfUserID;
  final String? Function() _currentRoute;

  /// How long the overlay rings before auto-rejecting.
  final Duration timeout;

  /// Currently ringing invite, or null when idle.
  final current = Rxn<RtcIncomingCall>();

  /// True while accept/reject is talking to the backend.
  final busy = false.obs;

  final _resolving = <String>{};
  final _cancelled = <String>{};
  final _handled = <String, DateTime>{};
  static const _handledTtl = Duration(minutes: 2);

  Timer? _timeoutTimer;
  bool _disposed = false;

  @override
  void onInit() {
    super.onInit();
    unawaited(_registerListener());
  }

  Future<void> _registerListener() async {
    try {
      await OpenIM.iMManager.setRtcSignalListener(
        OnRtcSignalListener(
          onRtcSignal: (signal) => unawaited(handleSignal(signal)),
        ),
      );
    } catch (e) {
      Logger.print('RTC signal listener registration failed: $e');
    }
  }

  @override
  void onClose() {
    unawaited(_release());
    super.onClose();
  }

  Future<void> _release() async {
    if (_disposed) return;
    _disposed = true;
    _stopTimeout();
    try {
      await _ringer.stop();
    } catch (_) {}
    try {
      await OpenIM.iMManager.removeRtcSignalListener();
    } catch (_) {}
  }

  /// Entry point for the SDK listener. Safe to call from tests.
  Future<void> handleSignal(RtcSignal signal) async {
    if (_disposed) return;
    final roomID = signal.roomID.trim();
    if (roomID.isEmpty) return;

    // Ignore our own signals (multi-connection echo protection).
    final self = _selfUserID();
    if (self.isNotEmpty && signal.fromUserID == self) return;

    if (signal.isInvite) {
      await _onInvite(signal);
      return;
    }

    if (signal.isEnding) {
      await _onEnding(roomID);
      return;
    }

    // Server-originated state events (signalType 0) carry the event name in
    // the JSON payload.
    final event = signal.event ?? signal.dataJson['event'];
    if (event == 'rtc_invite') {
      await _onInvite(signal);
    } else if (event == 'rtc_room_finished' || event == 'rtc_cancel') {
      await _onEnding(roomID);
    }
  }

  Future<void> _onInvite(RtcSignal signal) async {
    final roomID = signal.roomID.trim();
    if (roomID.isEmpty) return;
    if (_currentRoute() == AppRoutes.rtcCall) return;
    if (_wasHandled(roomID)) return;
    if (current.value != null) return; // already ringing another invite
    if (_resolving.contains(roomID)) return; // duplicate while resolving
    if (!_canShowOverlay()) {
      // App not alive / no navigator: the caller's meeting card is the
      // fallback entry point.
      Logger.print('RTC invite $roomID ignored: overlay unavailable');
      return;
    }

    _resolving.add(roomID);
    try {
      RtcMeeting? meeting;
      try {
        meeting = await _api.meetingInfo(roomID);
      } catch (e) {
        Logger.print('RTC invite meetingInfo failed: $e');
      }

      final payload = signal.dataJson;
      final callerID = _firstNonEmpty([
        signal.fromUserID,
        _asString(payload['callerUserID']),
        _asString(payload['inviterUserID']),
        meeting?.hostUserID ?? '',
      ]);
      var callerName = _asString(payload['callerName']);
      String? callerFaceURL;
      if (callerID.isNotEmpty) {
        try {
          final profile = await _profileResolver(callerID);
          if (profile.name.trim().isNotEmpty) callerName = profile.name;
          if (profile.faceURL != null && profile.faceURL!.isNotEmpty) {
            callerFaceURL = profile.faceURL;
          }
        } catch (e) {
          Logger.print('RTC invite profile resolution failed: $e');
        }
      }
      if (callerName.trim().isEmpty) callerName = callerID;

      final video = _readVideo(payload);
      final meetingName = _firstNonEmpty([
        _asString(payload['meetingName']),
        meeting?.meetingName ?? '',
      ]);
      final conversationID = _asString(payload['conversationID']);
      final groupID = _firstNonEmpty([
        _asString(payload['groupID']),
        // `sg_<groupID>` is the group conversation format; legacy frames only
        // carried the conversation id.
        conversationID.startsWith('sg_') ? conversationID.substring(3) : '',
      ]);

      // Cancelled or superseded while resolving.
      if (_disposed ||
          _cancelled.remove(roomID) ||
          current.value != null ||
          _currentRoute() == AppRoutes.rtcCall) {
        return;
      }

      final call = RtcIncomingCall(
        roomID: roomID,
        callerUserID: callerID,
        callerName: callerName,
        callerFaceURL: callerFaceURL,
        meetingName: meetingName.isEmpty ? '通话邀请' : meetingName,
        video: video,
        groupID: groupID.isEmpty ? null : groupID,
        conversationID: conversationID.isEmpty ? null : conversationID,
        receivedAt: DateTime.now(),
      );
      current.value = call;
      _startTimeout(call);
      unawaited(_ringer.start(video: video));
      try {
        _showOverlay(call);
      } catch (e) {
        Logger.print('RTC invite overlay failed: $e');
      }
    } finally {
      _resolving.remove(roomID);
    }
  }

  Future<void> _onEnding(String roomID) async {
    final call = current.value;
    if (call == null || call.roomID != roomID) {
      // A cancel may race the async invite resolution.
      if (_resolving.contains(roomID)) _cancelled.add(roomID);
      return;
    }
    await _dismiss(notifyServer: false);
  }

  /// Accepts the ringing call: joins the room and opens the call page.
  Future<void> accept() async {
    final call = current.value;
    if (call == null || busy.value) return;
    busy.value = true;
    _stopTimeout();
    _markHandled(call.roomID);
    try {
      await _ringer.stop();
    } catch (_) {}

    final self = _selfUserID();
    if (self.isNotEmpty) {
      // Explicit accept signal (1004 type=2) → the caller marks the call
      // answered even without SFU media. Best-effort: joining still runs.
      try {
        await _api.acceptMeeting(
          roomID: call.roomID,
          userID: self,
          video: call.video,
        );
      } catch (e) {
        Logger.print('RTC accept signal failed: $e');
      }
      try {
        await _api.joinMeeting(roomID: call.roomID, userID: self);
      } catch (e) {
        // The call page retries the join on start; navigating regardless is
        // better than leaving the user stuck on the ringer.
        Logger.print('RTC accept join failed: $e');
      }
    }

    current.value = null;
    busy.value = false;
    try {
      _openCall(call);
    } catch (e) {
      Logger.print('RTC accept navigation failed: $e');
    }
  }

  /// Rejects the ringing call and notifies the caller.
  Future<void> reject() => _dismiss(notifyServer: true);

  /// Local dismissal (caller cancelled / timeout already handled).
  Future<void> cancel() => _dismiss(notifyServer: false);

  Future<void> _dismiss({required bool notifyServer}) async {
    final call = current.value;
    if (call == null || busy.value) return;
    busy.value = true;
    _stopTimeout();
    _markHandled(call.roomID);
    try {
      await _ringer.stop();
    } catch (_) {}

    if (notifyServer) {
      final self = _selfUserID();
      if (self.isNotEmpty) {
        try {
          await _api.rejectMeeting(
            roomID: call.roomID,
            userID: self,
            groupID: call.groupID,
          );
        } catch (e) {
          Logger.print('RTC reject failed: $e');
        }
      }
    }

    current.value = null;
    busy.value = false;
    try {
      _dismissOverlay();
    } catch (e) {
      Logger.print('RTC overlay dismiss failed: $e');
    }
  }

  void _startTimeout(RtcIncomingCall call) {
    _stopTimeout();
    if (timeout <= Duration.zero) return;
    _timeoutTimer = Timer(timeout, () {
      if (_disposed || current.value?.roomID != call.roomID) return;
      unawaited(_dismiss(notifyServer: true));
    });
  }

  void _stopTimeout() {
    _timeoutTimer?.cancel();
    _timeoutTimer = null;
  }

  bool _wasHandled(String roomID) {
    final at = _handled[roomID];
    if (at == null) return false;
    if (DateTime.now().difference(at) > _handledTtl) {
      _handled.remove(roomID);
      return false;
    }
    return true;
  }

  void _markHandled(String roomID) {
    final now = DateTime.now();
    _handled.removeWhere((_, at) => now.difference(at) > _handledTtl);
    _handled[roomID] = now;
  }

  static bool _readVideo(Map<String, dynamic> payload) {
    final value =
        payload['video'] ?? payload['isVideo'] ?? payload['videoCall'];
    if (value is bool) return value;
    if (value is num) return value != 0;
    if (value is String) {
      final normalized = value.toLowerCase();
      if (normalized == 'true' || normalized == '1') return true;
      if (normalized == 'false' || normalized == '0') return false;
    }
    // Legacy `/rtc-meeting/invite` frames only carry roomID; the card path is
    // a video meeting, so default to video when no media kind is present.
    return true;
  }

  static String _asString(Object? value) => value is String ? value : '';

  static String _firstNonEmpty(List<String> values) {
    for (final value in values) {
      if (value.trim().isNotEmpty) return value.trim();
    }
    return '';
  }

  // ─── production wiring (GetX navigation + IM SDK identity) ───

  static bool _defaultCanShowOverlay() => Get.key.currentState != null;

  static String? _defaultCurrentRoute() {
    try {
      return Get.currentRoute;
    } catch (_) {
      return null;
    }
  }

  static String _defaultSelfUserID() {
    try {
      return OpenIM.iMManager.userID;
    } catch (_) {
      return '';
    }
  }

  static String _defaultSelfName() {
    try {
      return OpenIM.iMManager.userInfo.nickname ?? '';
    } catch (_) {
      return '';
    }
  }

  static Future<RtcIncomingProfile> _defaultProfileResolver(
    String userID,
  ) async {
    try {
      final users =
          await OpenIM.iMManager.userManager.getUsersInfo(userIDList: [userID]);
      if (users.isNotEmpty) {
        final user = users.first;
        final nickname = user.nickname?.trim() ?? '';
        return (
          name: nickname.isEmpty ? userID : nickname,
          faceURL: user.faceURL,
        );
      }
    } catch (e) {
      Logger.print('RTC caller profile lookup failed: $e');
    }
    return (name: userID, faceURL: null);
  }

  static void _defaultShowOverlay(RtcIncomingCall call) {
    if (Get.key.currentState == null) return;
    Get.toNamed(AppRoutes.rtcIncoming);
  }

  static void _defaultDismissOverlay() {
    if (Get.currentRoute == AppRoutes.rtcIncoming) {
      Get.back();
    }
  }

  static void _defaultOpenCall(RtcIncomingCall call) {
    final selfUserID = _defaultSelfUserID();
    final selfName = _defaultSelfName();
    final args = RtcCallArgs(
      roomID: call.roomID,
      meetingName:
          call.meetingName.isNotEmpty ? call.meetingName : call.displayName,
      video: call.video,
      groupID: call.groupID,
      conversationID: call.conversationID,
      userID: selfUserID.isEmpty ? null : selfUserID,
      userName: selfName.isEmpty ? null : selfName,
    );
    if (Get.currentRoute == AppRoutes.rtcIncoming) {
      Get.offNamed(AppRoutes.rtcCall, arguments: args);
    } else {
      Get.toNamed(AppRoutes.rtcCall, arguments: args);
    }
  }
}
