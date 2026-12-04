/// Arguments for the RTC call/meeting page.
///
/// Two entry modes:
/// * create: [roomID] empty — the controller creates the meeting (and is host)
/// * join:   [roomID] set   — the controller fetches info and joins
class RtcCallArgs {
  /// Existing room to join. `null`/empty means "create a new meeting".
  final String? roomID;

  /// Meeting name shown in the top bar. For 1:1 calls this is usually the
  /// peer's display name.
  final String meetingName;

  /// Start with the local camera on (video call / video meeting).
  final bool video;

  /// Users invited right after the meeting is created. The backend
  /// `/rtc-meeting/invite` endpoint pushes an `rtc_invite` WS frame (and a
  /// 1004 signal for room participants) that the SDK surfaces to the
  /// incoming-call overlay.
  final List<String> inviteeIDs;

  /// Group this meeting belongs to (used for display / future group binding).
  final String? groupID;

  /// Conversation that launched the call (used for call history later).
  final String? conversationID;

  /// Current user overrides (otherwise resolved from the IM SDK).
  final String? userID;
  final String? userName;

  /// When true the controller starts connecting during `onInit`.
  final bool autoStart;

  const RtcCallArgs({
    this.roomID,
    required this.meetingName,
    this.video = true,
    this.inviteeIDs = const [],
    this.groupID,
    this.conversationID,
    this.userID,
    this.userName,
    this.autoStart = true,
  });

  bool get isJoin => roomID != null && roomID!.trim().isNotEmpty;

  static RtcCallArgs fromArguments(dynamic arguments) {
    if (arguments is RtcCallArgs) return arguments;
    if (arguments is Map) {
      final map = arguments.cast<String, dynamic>();
      final rawInvitees = map['inviteeIDs'] ?? map['invitees'];
      return RtcCallArgs(
        roomID: map['roomID'] as String?,
        meetingName: (map['meetingName'] as String?) ??
            (map['title'] as String?) ??
            '会议',
        video: map['video'] != false,
        inviteeIDs: rawInvitees is List
            ? rawInvitees.whereType<String>().toList()
            : const [],
        groupID: map['groupID'] as String?,
        conversationID: map['conversationID'] as String?,
        userID: map['userID'] as String?,
        userName: map['userName'] as String?,
        autoStart: map['autoStart'] != false,
      );
    }
    return const RtcCallArgs(meetingName: '会议');
  }
}
