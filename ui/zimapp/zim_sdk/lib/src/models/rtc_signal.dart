import 'dart:convert';

/// RTC signalling constants shared by the zim backend and clients.
///
/// The backend `SignalResp` protobuf carries `signalType` as an int:
/// 1=invite, 2=accept, 3=reject, 4=hungUp, 5=cancel. Server-originated room
/// state events use 0 and put the concrete event name in the JSON `data`
/// field (e.g. `{"event":"rtc_room_finished","roomID":"..."}`).
abstract class RtcSignalType {
  static const int state = 0;
  static const int invite = 1;
  static const int accept = 2;
  static const int reject = 3;
  static const int hangUp = 4;
  static const int cancel = 5;

  /// Maps the legacy JSON frame / notification event name to a signal type.
  ///
  /// `rtc_rejected` (group "invitee declined" tip) is deliberately absent: it
  /// is a non-terminal notification, not a `signalType=3` reject.
  static int? fromEvent(String event) {
    switch (event) {
      case 'rtc_invite':
        return invite;
      case 'rtc_accept':
        return accept;
      case 'rtc_reject':
        return reject;
      case 'rtc_hangup':
      case 'rtc_room_finished':
        return hangUp;
      case 'rtc_cancel':
        return cancel;
      default:
        return null;
    }
  }
}

/// One RTC signal surfaced from the WebSocket: either a protobuf
/// `SignalResp` (1004), a legacy JSON `rtc_*` frame, or an `rtc_*` business
/// notification (2001).
class RtcSignal {
  const RtcSignal({
    required this.roomID,
    required this.signalType,
    required this.fromUserID,
    required this.data,
    this.event,
  });

  /// Meeting / room the signal belongs to.
  final String roomID;

  /// One of [RtcSignalType]; 0 means a server-originated state event.
  final int signalType;

  /// User that produced the signal. May be empty for server events.
  final String fromUserID;

  /// Raw signal payload. For 1004 frames this is the protobuf `data` field;
  /// for legacy events it is the JSON-encoded frame.
  final String data;

  /// Legacy event name (`rtc_invite`, `rtc_room_finished`, ...) when the
  /// signal came from a JSON frame or business notification.
  final String? event;

  bool get isInvite =>
      event == 'rtc_invite' || signalType == RtcSignalType.invite;

  bool get isAccept =>
      event == 'rtc_accept' || signalType == RtcSignalType.accept;

  bool get isReject =>
      event == 'rtc_reject' || signalType == RtcSignalType.reject;

  /// Group-meeting "an invitee declined" tip (`rtc_rejected` 2001 business
  /// notification). Unlike [isReject] it never ends the call: the group
  /// meeting keeps going and the host only shows a transient tip.
  bool get isRejectedTip => event == 'rtc_rejected';

  bool get isHangUp =>
      event == 'rtc_hangup' ||
      event == 'rtc_room_finished' ||
      signalType == RtcSignalType.hangUp;

  bool get isCancel =>
      event == 'rtc_cancel' || signalType == RtcSignalType.cancel;

  bool get isEnding => isReject || isHangUp || isCancel;

  /// Decodes [data] as a JSON object. The payload may itself be a JSON string
  /// (the backend HTTP signal endpoint carries an opaque string), so one
  /// extra decode round is attempted. Returns an empty map when unparseable.
  Map<String, dynamic> get dataJson {
    Object? decoded = _tryDecode(data);
    if (decoded is String) decoded = _tryDecode(decoded);
    if (decoded is Map) {
      try {
        return decoded.cast<String, dynamic>();
      } catch (_) {
        return const {};
      }
    }
    return const {};
  }

  static Object? _tryDecode(String raw) {
    final text = raw.trim();
    if (text.isEmpty) return null;
    if (!text.startsWith('{') && !text.startsWith('[')) return null;
    try {
      return jsonDecode(text);
    } catch (_) {
      return null;
    }
  }

  @override
  String toString() => 'RtcSignal(roomID: $roomID, signalType: $signalType, '
      'fromUserID: $fromUserID, event: $event)';
}
