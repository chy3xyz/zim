import 'dart:convert';

import 'package:test/test.dart';
import 'package:zim_sdk/zim_sdk.dart';

List<int> _varint(int value) {
  final out = <int>[];
  var v = value;
  while (true) {
    final b = v & 0x7f;
    v >>= 7;
    if (v == 0) {
      out.add(b);
      break;
    }
    out.add(b | 0x80);
  }
  return out;
}

List<int> _tag(int field, int wire) => _varint((field << 3) | wire);

List<int> _bytesField(int field, List<int> bytes) =>
    [..._tag(field, 2), ..._varint(bytes.length), ...bytes];

List<int> _stringField(int field, String value) =>
    _bytesField(field, utf8.encode(value));

List<int> _intField(int field, int value) =>
    [..._tag(field, 0), ..._varint(value)];

void main() {
  test('decodes 2001 PushMessages map into Message', () {
    final msgData = [
      ..._stringField(1, 'sender-1'),
      ..._stringField(2, 'receiver-1'),
      ..._stringField(3, ''),
      ..._stringField(4, 'client-1'),
      ..._stringField(5, 'server-1'),
      ..._intField(9, 1),
      ..._intField(11, MessageType.text),
      ..._stringField(12, '{"content":"hello-push"}'),
      ..._intField(14, 7),
      ..._intField(15, 1700000000000),
    ];
    final pull = _bytesField(1, msgData);
    final entry = [
      ..._stringField(1, 'si_sender-1_receiver-1'),
      ..._bytesField(2, pull),
    ];
    final push = _bytesField(1, entry);

    final messages = PushCodec.decodePushMessages(base64Encode(push));
    expect(messages, hasLength(1));
    final msg = messages.first;
    expect(msg.sendID, 'sender-1');
    expect(msg.recvID, 'receiver-1');
    expect(msg.clientMsgID, 'client-1');
    expect(msg.seq, 7);
    expect(msg.status, MessageStatus.succeeded);
    expect(msg.textElem?.content, 'hello-push');
  });

  test('decodes media content in push payload', () {
    final msgData = [
      ..._stringField(1, 'a'),
      ..._intField(11, MessageType.picture),
      ..._stringField(
          12,
          '{"sourcePath":"a.jpg",'
          '"sourcePicture":{"url":"https://x/a.jpg"}}'),
      ..._intField(14, 1),
    ];
    final push = _bytesField(1, [
      ..._bytesField(2, _bytesField(1, msgData)),
    ]);
    final msg = PushCodec.decodePushMessages(base64Encode(push)).single;
    expect(msg.pictureElem?.sourcePicture?.url, 'https://x/a.jpg');
  });

  group('legacy JSON recall frame', () {
    test('parses conversationID/seq/isRecall', () {
      final data =
          '{"conversationID":"si_user-a_user-b","seq":5,"isRecall":true}';
      expect(PushCodec.isJsonPayload(data), isTrue);
      final frame = PushCodec.decodeLegacyRecall(data);
      expect(frame, isNotNull);
      expect(frame!.conversationID, 'si_user-a_user-b');
      expect(frame.seq, 5);
    });

    test('accepts numeric strings, optional userID and revokeTime', () {
      final data = '{"conversationID":"sg_g1","seq":"42",'
          '"isRecall":true,"userID":"user-b","revokeTime":1700000000123}';
      final frame = PushCodec.decodeLegacyRecall(data);
      expect(frame?.seq, 42);
      expect(frame?.userID, 'user-b');
      expect(frame?.revokeTime, 1700000000123);
    });

    test('rejects non-recall JSON and protobuf payloads', () {
      expect(
        PushCodec.decodeLegacyRecall(
            '{"conversationID":"si_a_b","seq":5,"isRecall":false}'),
        isNull,
      );
      expect(
        PushCodec.decodeLegacyRecall('{"conversationID":"si_a_b"}'),
        isNull,
      );
      expect(PushCodec.decodeLegacyRecall(base64Encode([1, 2, 3])), isNull);
      expect(PushCodec.decodeLegacyRecall('not-json'), isNull);
      expect(PushCodec.decodeLegacyRecall('[]'), isNull);
    });
  });
}
