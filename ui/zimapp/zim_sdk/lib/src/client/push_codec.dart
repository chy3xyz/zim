import 'dart:convert';
import 'dart:typed_data';

import '../enum/message_status.dart';
import '../models/message.dart';
import '../models/rtc_signal.dart';

/// Decodes the base64 protobuf payload carried by a 2001 PushMsg envelope.
///
/// Wire shape (mirrors `src/proto/sdkws.zig`):
///   PushMessages { map<string, PullMsgs> msgs = 1; notification_msgs = 2; }
///   PushMsgsEntry { string conversation_id = 1; PullMsgs pull = 2; }
///   PullMsgs { repeated MsgData msgs = 1; bool is_end = 2; int64 end_seq = 3; }
class PushCodec {
  PushCodec._();

  /// True when a 2001 `data` payload is a JSON envelope instead of the
  /// base64 protobuf `PushMessages` (the backend still emits the legacy
  /// recall frame for old clients).
  static bool isJsonPayload(String data) => data.trimLeft().startsWith('{');

  /// Parses the legacy JSON recall frame:
  /// `{"conversationID":"si_a_b","seq":5,"isRecall":true}`.
  ///
  /// Returns null when the payload is not a JSON object, is not a recall, or
  /// lacks the conversation/seq pair.
  static RecallFrame? decodeLegacyRecall(String data) {
    if (!isJsonPayload(data)) return null;
    final Object? decoded;
    try {
      decoded = jsonDecode(data);
    } catch (_) {
      return null;
    }
    if (decoded is! Map) return null;
    if (decoded['isRecall'] != true) return null;
    final conversationID = '${decoded['conversationID'] ?? ''}';
    final seq = _asInt(decoded['seq']);
    if (conversationID.isEmpty || seq <= 0) return null;
    return RecallFrame(
      conversationID: conversationID,
      seq: seq,
      revokeTime: _asIntOrNull(decoded['revokeTime']),
      userID: decoded['userID'] is String ? decoded['userID'] as String : null,
    );
  }

  static int _asInt(dynamic value) {
    if (value is int) return value;
    if (value is num) return value.toInt();
    return int.tryParse('$value') ?? 0;
  }

  static int? _asIntOrNull(dynamic value) {
    if (value == null) return null;
    if (value is int) return value;
    if (value is num) return value.toInt();
    return int.tryParse('$value');
  }

  /// All pushed messages (normal + `notification_msgs`), retained for
  /// backwards compatibility. Prefer [decodePushPayload] to keep them apart.
  static List<Message> decodePushMessages(String base64Data) {
    final payload = decodePushPayload(base64Data);
    return [...payload.messages, ...payload.notifications];
  }

  /// Full 2001 payload, keeping normal messages and system notifications
  /// (`notificationMsgs`) separate so the dispatcher can route them.
  static PushPayload decodePushPayload(String base64Data) {
    if (base64Data.isEmpty) return PushPayload.empty;
    final bytes = base64Decode(base64Data);
    final reader = _PbReader(bytes);
    final messages = <Message>[];
    final notifications = <Message>[];
    while (!reader.eof) {
      final tag = reader.readTag();
      if (tag.field == 1) {
        messages.addAll(_decodeEntry(reader.readBytes()));
      } else if (tag.field == 2) {
        notifications.addAll(_decodeEntry(reader.readBytes()));
      } else {
        reader.skip(tag.wire);
      }
    }
    return PushPayload(messages: messages, notifications: notifications);
  }

  /// Decodes the base64 protobuf `SignalResp` carried by a 1004 frame.
  ///
  /// Shape (mirrors `src/proto/sdkws.zig`):
  ///   SignalResp { string room_id = 1; int32 signal_type = 2;
  ///                string user_id = 3; bytes data = 4; }
  static RtcSignal? decodeRtcSignal(String base64Data) {
    if (base64Data.isEmpty) return null;
    try {
      final reader = _PbReader(base64Decode(base64Data));
      var roomID = '';
      var signalType = 0;
      var fromUserID = '';
      var data = '';
      while (!reader.eof) {
        final tag = reader.readTag();
        switch (tag.field) {
          case 1:
            roomID = reader.readString();
          case 2:
            signalType = reader.readVarint();
          case 3:
            fromUserID = reader.readString();
          case 4:
            data = reader.readString();
          default:
            reader.skip(tag.wire);
        }
      }
      if (roomID.isEmpty) return null;
      return RtcSignal(
        roomID: roomID,
        signalType: signalType,
        fromUserID: fromUserID,
        data: data,
        event: _eventForSignalType(signalType),
      );
    } catch (_) {
      return null;
    }
  }

  static String? _eventForSignalType(int signalType) {
    switch (signalType) {
      case RtcSignalType.invite:
        return 'rtc_invite';
      case RtcSignalType.accept:
        return 'rtc_accept';
      case RtcSignalType.reject:
        return 'rtc_reject';
      case RtcSignalType.hangUp:
        return 'rtc_hangup';
      case RtcSignalType.cancel:
        return 'rtc_cancel';
      default:
        return null;
    }
  }

  static List<Message> _decodeEntry(Uint8List bytes) {
    final reader = _PbReader(bytes);
    var conversationID = '';
    final pulls = <Uint8List>[];
    while (!reader.eof) {
      final tag = reader.readTag();
      if (tag.field == 1) {
        conversationID = reader.readString();
      } else if (tag.field == 2) {
        pulls.add(reader.readBytes());
      } else {
        reader.skip(tag.wire);
      }
    }
    final out = <Message>[];
    for (final pull in pulls) {
      for (final msg in _decodePull(pull)) {
        msg.conversationID =
            conversationID.isEmpty ? msg.conversationID : conversationID;
        out.add(msg);
      }
    }
    return out;
  }

  static List<Message> _decodePull(Uint8List bytes) {
    final reader = _PbReader(bytes);
    final out = <Message>[];
    while (!reader.eof) {
      final tag = reader.readTag();
      if (tag.field == 1) {
        out.add(_decodeMsgData(reader.readBytes()));
      } else {
        reader.skip(tag.wire);
      }
    }
    return out;
  }

  static Message _decodeMsgData(Uint8List bytes) {
    final reader = _PbReader(bytes);
    var sendID = '';
    var recvID = '';
    var groupID = '';
    var clientMsgID = '';
    var serverMsgID = '';
    var senderNickname = '';
    var senderFaceUrl = '';
    var content = '';
    var attachedInfo = '';
    var ex = '';
    var senderPlatformID = 0;
    var sessionType = 1;
    var msgFrom = 0;
    var contentType = 101;
    var seq = 0;
    var sendTime = 0;
    var createTime = 0;
    var status = 0;
    var isRead = false;
    final atUserIDList = <String>[];

    while (!reader.eof) {
      final tag = reader.readTag();
      switch (tag.field) {
        case 1:
          sendID = reader.readString();
        case 2:
          recvID = reader.readString();
        case 3:
          groupID = reader.readString();
        case 4:
          clientMsgID = reader.readString();
        case 5:
          serverMsgID = reader.readString();
        case 6:
          senderPlatformID = reader.readVarint();
        case 7:
          senderNickname = reader.readString();
        case 8:
          senderFaceUrl = reader.readString();
        case 9:
          sessionType = reader.readVarint();
        case 10:
          msgFrom = reader.readVarint();
        case 11:
          contentType = reader.readVarint();
        case 12:
          content = reader.readString();
        case 14:
          seq = reader.readVarint();
        case 15:
          sendTime = reader.readVarint();
        case 16:
          createTime = reader.readVarint();
        case 17:
          status = reader.readVarint();
        case 18:
          isRead = reader.readVarint() != 0;
        case 21:
          atUserIDList.add(reader.readString());
        case 22:
          attachedInfo = reader.readString();
        case 23:
          ex = reader.readString();
        default:
          reader.skip(tag.wire);
      }
    }

    return Message.fromJson({
      'sendID': sendID,
      'recvID': recvID,
      'groupID': groupID,
      'clientMsgID': clientMsgID,
      'serverMsgID': serverMsgID,
      'senderPlatformID': senderPlatformID,
      'senderNickname': senderNickname,
      'senderFaceUrl': senderFaceUrl,
      'sessionType': sessionType,
      'msgFrom': msgFrom,
      'contentType': contentType,
      'content': content,
      'seq': seq,
      'sendTime': sendTime,
      'createTime': createTime == 0 ? sendTime : createTime,
      // Real-time pushes don't echo the stored status; a pushed row is final.
      'status': status == 0 ? MessageStatus.succeeded : status,
      'isRead': isRead,
      'attachedInfo': attachedInfo,
      'ex': ex,
      if (atUserIDList.isNotEmpty) 'atUserIDList': atUserIDList,
    });
  }
}

/// Parsed legacy JSON recall frame (`isRecall: true`).
class RecallFrame {
  const RecallFrame({
    required this.conversationID,
    required this.seq,
    this.revokeTime,
    this.userID,
  });

  final String conversationID;
  final int seq;
  final int? revokeTime;
  final String? userID;
}

class PushPayload {
  const PushPayload({
    required this.messages,
    required this.notifications,
  });

  static const empty = PushPayload(messages: [], notifications: []);

  /// Regular chat messages delivered through `PushMessages.msgs`.
  final List<Message> messages;

  /// System tips (friend/group/revoke/read-receipt) delivered through
  /// `PushMessages.notification_msgs`.
  final List<Message> notifications;

  bool get isEmpty => messages.isEmpty && notifications.isEmpty;
}

class _PbReader {
  _PbReader(this._bytes);

  final Uint8List _bytes;
  int _pos = 0;

  bool get eof => _pos >= _bytes.length;

  ({int field, int wire}) readTag() {
    final tag = readVarint();
    return (field: tag >> 3, wire: tag & 7);
  }

  int readVarint() {
    var result = 0;
    var shift = 0;
    while (true) {
      if (_pos >= _bytes.length) {
        throw const FormatException('truncated varint');
      }
      final b = _bytes[_pos++];
      result |= (b & 0x7f) << shift;
      if ((b & 0x80) == 0) break;
      shift += 7;
      if (shift > 63) {
        throw const FormatException('varint too long');
      }
    }
    return result;
  }

  Uint8List readBytes() {
    final length = readVarint();
    if (length < 0 || _pos + length > _bytes.length) {
      throw const FormatException('truncated bytes');
    }
    final out = Uint8List.sublistView(_bytes, _pos, _pos + length);
    _pos += length;
    return out;
  }

  String readString() => utf8.decode(readBytes(), allowMalformed: true);

  void skip(int wire) {
    switch (wire) {
      case 0:
        readVarint();
      case 1:
        _pos += 8;
      case 2:
        readBytes();
      case 5:
        _pos += 4;
      default:
        throw FormatException('unsupported wire type: $wire');
    }
    if (_pos > _bytes.length) {
      throw const FormatException('truncated field');
    }
  }
}
