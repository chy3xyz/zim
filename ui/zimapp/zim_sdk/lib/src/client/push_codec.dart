import 'dart:convert';
import 'dart:typed_data';

import '../enum/message_status.dart';
import '../models/message.dart';

/// Decodes the base64 protobuf payload carried by a 2001 PushMsg envelope.
///
/// Wire shape (mirrors `src/proto/sdkws.zig`):
///   PushMessages { map<string, PullMsgs> msgs = 1; notification_msgs = 2; }
///   PushMsgsEntry { string conversation_id = 1; PullMsgs pull = 2; }
///   PullMsgs { repeated MsgData msgs = 1; bool is_end = 2; int64 end_seq = 3; }
class PushCodec {
  PushCodec._();

  static List<Message> decodePushMessages(String base64Data) {
    if (base64Data.isEmpty) return const [];
    final bytes = base64Decode(base64Data);
    final reader = _PbReader(bytes);
    final out = <Message>[];
    while (!reader.eof) {
      final tag = reader.readTag();
      if (tag.field == 1 || tag.field == 2) {
        out.addAll(_decodeEntry(reader.readBytes()));
      } else {
        reader.skip(tag.wire);
      }
    }
    return out;
  }

  static List<Message> _decodeEntry(Uint8List bytes) {
    final reader = _PbReader(bytes);
    final out = <Message>[];
    while (!reader.eof) {
      final tag = reader.readTag();
      if (tag.field == 2) {
        out.addAll(_decodePull(reader.readBytes()));
      } else {
        reader.skip(tag.wire);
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
