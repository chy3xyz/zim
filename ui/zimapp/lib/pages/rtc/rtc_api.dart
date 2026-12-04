import 'package:openim_common/openim_common.dart';

/// Meeting projection returned by `/rtc-meeting/info` and `/list`.
class RtcMeeting {
  final String roomID;
  final String meetingName;
  final String hostUserID;
  final int status;
  final int createTime;
  final int layout;
  final String? recordID;

  const RtcMeeting({
    required this.roomID,
    required this.meetingName,
    required this.hostUserID,
    this.status = 1,
    this.createTime = 0,
    this.layout = 1,
    this.recordID,
  });

  bool get isActive => status == 1;

  bool get isRecording => recordID != null && recordID!.isNotEmpty;

  factory RtcMeeting.fromJson(Map<String, dynamic> json) => RtcMeeting(
        roomID: _asString(json['roomID'] ?? json['roomId']),
        meetingName: _asString(json['meetingName']),
        hostUserID: _asString(json['hostUserID'] ?? json['hostUserId']),
        status: _asInt(json['status'], fallback: 1),
        createTime: _asInt(json['createTime']),
        layout: _asInt(json['layout'], fallback: 1),
        recordID: _asNullableString(json['recordID'] ?? json['recordId']),
      );

  RtcMeeting copyWith(
          {int? layout, String? recordID, bool clearRecord = false}) =>
      RtcMeeting(
        roomID: roomID,
        meetingName: meetingName,
        hostUserID: hostUserID,
        status: status,
        createTime: createTime,
        layout: layout ?? this.layout,
        recordID: clearRecord ? null : (recordID ?? this.recordID),
      );
}

/// SFU access returned by `/rtc-meeting/join`.
///
/// `data == null` from the backend means the deployment is signalling-only
/// (no SFU configured): the room still works, media does not.
class RtcSfuAccess {
  final String roomID;
  final String sfuToken;
  final String sfuUrl;
  final String role;

  const RtcSfuAccess({
    required this.roomID,
    required this.sfuToken,
    required this.sfuUrl,
    this.role = 'participant',
  });

  bool get isHost => role == 'host';

  bool get isViewer => role == 'viewer';

  /// LiveKit expects a `ws://` / `wss://` URL. Operators often configure the
  /// SFU as `http(s)://`; normalize it here so the media client can connect.
  String get connectUrl {
    if (sfuUrl.startsWith('https://')) {
      return 'wss://${sfuUrl.substring('https://'.length)}';
    }
    if (sfuUrl.startsWith('http://')) {
      return 'ws://${sfuUrl.substring('http://'.length)}';
    }
    return sfuUrl;
  }

  factory RtcSfuAccess.fromJson(Map<String, dynamic> json) => RtcSfuAccess(
        roomID: _asString(json['roomID'] ?? json['roomId']),
        sfuToken: _asString(json['sfuToken']),
        sfuUrl: _asString(json['sfuUrl']),
        role: _asString(json['role']).isEmpty
            ? 'participant'
            : _asString(json['role']),
      );
}

/// Network boundary for the RTC controller. Tests inject a fake; production
/// uses [HttpRtcApiClient].
abstract class RtcApiClient {
  Future<RtcMeeting> createMeeting({
    required String meetingName,
    required String hostUserID,
    String? roomID,
  });

  Future<RtcSfuAccess?> joinMeeting({
    required String roomID,
    required String userID,
  });

  Future<RtcMeeting?> meetingInfo(String roomID);

  Future<List<RtcMeeting>> listMeetings();

  Future<void> leaveMeeting({
    required String roomID,
    required String userID,
  });

  Future<void> rejectMeeting({
    required String roomID,
    required String userID,
  });

  /// Caller-side cancel while the call is still ringing. Fans out a 1004
  /// `signalType=5` to participants/invitees and closes the room; prefer this
  /// over [leaveMeeting] when nobody has answered yet.
  Future<void> cancelMeeting({required String roomID});

  Future<void> closeMeeting({
    required String roomID,
    required String userID,
  });

  /// Rings [userIDs]. [video] must reflect the call kind so the callee's
  /// overlay renders voice or video UI (`false` = voice).
  Future<void> inviteToMeeting({
    required String roomID,
    required List<String> userIDs,
    required bool video,
  });

  Future<void> kickFromMeeting({
    required String roomID,
    required String userID,
  });

  Future<void> muteParticipant({
    required String roomID,
    required String userID,
  });

  Future<void> unmuteParticipant({
    required String roomID,
    required String userID,
  });

  Future<void> setVideoOn({
    required String roomID,
    required String userID,
  });

  Future<void> setVideoOff({
    required String roomID,
    required String userID,
  });

  Future<void> transferHost({
    required String roomID,
    required String oldHostUserID,
    required String newHostUserID,
  });

  Future<void> setLayout({
    required String roomID,
    required int layout,
  });

  /// Returns the SFU egress id when the media plane is configured; `null` for
  /// the legacy local record marker / signalling-only deployments.
  Future<String?> startRecording(String roomID);

  Future<void> stopRecording(String roomID);

  Future<void> sendSignal({
    required String roomID,
    required String userID,
    required String signal,
  });
}

class HttpRtcApiClient implements RtcApiClient {
  const HttpRtcApiClient();

  @override
  Future<RtcMeeting> createMeeting({
    required String meetingName,
    required String hostUserID,
    String? roomID,
  }) async {
    final data = await Apis.rtcCreateMeeting(
      meetingName: meetingName,
      hostUserID: hostUserID,
      roomID: roomID,
    );
    final room = _asMap(data)['roomID'];
    final createdRoomID = room is String && room.isNotEmpty
        ? room
        : (roomID ?? _asString(_asMap(data)['roomId']));
    if (createdRoomID.isEmpty) {
      throw const RtcApiException(-1, '创建会议失败：响应缺少 roomID');
    }
    return RtcMeeting(
      roomID: createdRoomID,
      meetingName: meetingName,
      hostUserID: hostUserID,
      status: 1,
      layout: 1,
    );
  }

  @override
  Future<RtcSfuAccess?> joinMeeting({
    required String roomID,
    required String userID,
  }) async {
    final data = await Apis.rtcJoinMeeting(roomID: roomID, userID: userID);
    final map = _asMapOrNull(data);
    if (map == null) return null;
    final access = RtcSfuAccess.fromJson(map);
    if (access.sfuToken.isEmpty || access.sfuUrl.isEmpty) return null;
    return access;
  }

  @override
  Future<RtcMeeting?> meetingInfo(String roomID) async {
    final data = await Apis.rtcMeetingInfo(roomID);
    final map = _asMapOrNull(data);
    return map == null ? null : RtcMeeting.fromJson(map);
  }

  @override
  Future<List<RtcMeeting>> listMeetings() async {
    final data = await Apis.rtcMeetingList();
    final raw = _asMapOrNull(data)?['meetings'];
    if (raw is! List) return const [];
    return raw
        .whereType<Map>()
        .map((e) => RtcMeeting.fromJson(e.cast<String, dynamic>()))
        .toList();
  }

  @override
  Future<void> leaveMeeting({
    required String roomID,
    required String userID,
  }) async {
    await Apis.rtcLeaveMeeting(roomID: roomID, userID: userID);
  }

  @override
  Future<void> rejectMeeting({
    required String roomID,
    required String userID,
  }) async {
    await Apis.rtcRejectMeeting(roomID: roomID, userID: userID);
  }

  @override
  Future<void> cancelMeeting({required String roomID}) async {
    await Apis.rtcCancelMeeting(roomID: roomID);
  }

  @override
  Future<void> closeMeeting({
    required String roomID,
    required String userID,
  }) async {
    await Apis.rtcCloseMeeting(roomID: roomID, userID: userID);
  }

  @override
  Future<void> inviteToMeeting({
    required String roomID,
    required List<String> userIDs,
    required bool video,
  }) async {
    if (userIDs.isEmpty) return;
    await Apis.rtcInviteToMeeting(
      roomID: roomID,
      userIDs: userIDs,
      video: video,
    );
  }

  @override
  Future<void> kickFromMeeting({
    required String roomID,
    required String userID,
  }) async {
    await Apis.rtcKickFromMeeting(roomID: roomID, userID: userID);
  }

  @override
  Future<void> muteParticipant({
    required String roomID,
    required String userID,
  }) async {
    await Apis.rtcMuteInMeeting(roomID: roomID, userID: userID);
  }

  @override
  Future<void> unmuteParticipant({
    required String roomID,
    required String userID,
  }) async {
    await Apis.rtcUnmuteInMeeting(roomID: roomID, userID: userID);
  }

  @override
  Future<void> setVideoOn({
    required String roomID,
    required String userID,
  }) async {
    await Apis.rtcMeetingVideoOn(roomID: roomID, userID: userID);
  }

  @override
  Future<void> setVideoOff({
    required String roomID,
    required String userID,
  }) async {
    await Apis.rtcMeetingVideoOff(roomID: roomID, userID: userID);
  }

  @override
  Future<void> transferHost({
    required String roomID,
    required String oldHostUserID,
    required String newHostUserID,
  }) async {
    await Apis.rtcTransferMeetingHost(
      roomID: roomID,
      oldHostUserID: oldHostUserID,
      newHostUserID: newHostUserID,
    );
  }

  @override
  Future<void> setLayout({
    required String roomID,
    required int layout,
  }) async {
    await Apis.rtcSetMeetingLayout(roomID: roomID, layout: layout);
  }

  @override
  Future<String?> startRecording(String roomID) async {
    final data = await Apis.rtcStartMeetingRecord(roomID);
    final recordID = _asMapOrNull(data)?['recordID'];
    return recordID is String && recordID.isNotEmpty ? recordID : null;
  }

  @override
  Future<void> stopRecording(String roomID) async {
    await Apis.rtcStopMeetingRecord(roomID);
  }

  @override
  Future<void> sendSignal({
    required String roomID,
    required String userID,
    required String signal,
  }) async {
    await Apis.rtcSendMeetingSignal(
      roomID: roomID,
      userID: userID,
      signal: signal,
    );
  }
}

String _asString(dynamic value) => value is String ? value : '';

String? _asNullableString(dynamic value) =>
    value is String && value.isNotEmpty ? value : null;

int _asInt(dynamic value, {int fallback = 0}) {
  if (value is int) return value;
  if (value is num) return value.toInt();
  return int.tryParse('$value') ?? fallback;
}

Map<String, dynamic> _asMap(dynamic value) {
  if (value is Map) return value.cast<String, dynamic>();
  return const {};
}

Map<String, dynamic>? _asMapOrNull(dynamic value) {
  if (value is Map) return value.cast<String, dynamic>();
  return null;
}
