/// One incoming RTC call/meeting invite shown by the global ring overlay.
class RtcIncomingCall {
  const RtcIncomingCall({
    required this.roomID,
    required this.callerUserID,
    required this.callerName,
    required this.meetingName,
    this.callerFaceURL,
    this.video = true,
    this.groupID,
    this.conversationID,
    this.receivedAt,
  });

  final String roomID;

  /// User that created the meeting / sent the invite. May be empty when the
  /// backend did not include it (the service falls back to `meetingInfo`).
  final String callerUserID;

  final String callerName;
  final String? callerFaceURL;
  final String meetingName;

  /// `true` for a video call, `false` for voice. Legacy `rtc_invite` frames
  /// do not carry the media kind, so the service defaults to video for those
  /// (the only invite path available without a backend change).
  final bool video;

  /// Group the meeting belongs to (empty/null for 1:1 calls). Carried in the
  /// 1004 invite payload and echoed on reject so the host can show the group
  /// "invitee declined" tip.
  final String? groupID;

  final String? conversationID;
  final DateTime? receivedAt;

  /// Name used in the overlay and as the call page title.
  String get displayName {
    if (callerName.trim().isNotEmpty) return callerName.trim();
    if (meetingName.trim().isNotEmpty) return meetingName.trim();
    return '未知来电';
  }

  bool get isVideo => video;

  RtcIncomingCall copyWith({
    String? callerUserID,
    String? callerName,
    String? callerFaceURL,
    String? meetingName,
    bool? video,
    String? groupID,
    String? conversationID,
  }) =>
      RtcIncomingCall(
        roomID: roomID,
        callerUserID: callerUserID ?? this.callerUserID,
        callerName: callerName ?? this.callerName,
        callerFaceURL: callerFaceURL ?? this.callerFaceURL,
        meetingName: meetingName ?? this.meetingName,
        video: video ?? this.video,
        groupID: groupID ?? this.groupID,
        conversationID: conversationID ?? this.conversationID,
        receivedAt: receivedAt,
      );

  @override
  String toString() =>
      'RtcIncomingCall(roomID: $roomID, caller: $callerUserID, video: $video)';
}
