import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:zim_sdk/zim_sdk.dart';
import 'package:zim_sdk/src/client/method_channel.dart';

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

String _signalFrame({
  required String roomID,
  required int signalType,
  String fromUserID = '',
  String data = '',
}) =>
    base64Encode([
      ..._stringField(1, roomID),
      ..._intField(2, signalType),
      ..._stringField(3, fromUserID),
      ..._stringField(4, data),
    ]);

List<int> _msgData({
  required String sendID,
  required String content,
  int contentType = MessageType.businessNotification,
  int sessionType = 3,
  String conversationID = 'n_room-1',
}) {
  final msg = [
    ..._stringField(1, sendID),
    ..._stringField(2, 'user-a'),
    ..._stringField(4, 'client-${DateTime.now().microsecondsSinceEpoch}'),
    ..._intField(9, sessionType),
    ..._intField(11, contentType),
    ..._stringField(12, content),
  ];
  final entry = [
    ..._stringField(1, conversationID),
    ..._bytesField(2, _bytesField(1, msg)),
  ];
  return _bytesField(2, entry);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('decodes a 1004 SignalResp protobuf frame', () {
    final signal = PushCodec.decodeRtcSignal(
      _signalFrame(
        roomID: 'room-1',
        signalType: RtcSignalType.invite,
        fromUserID: 'user-b',
        data: '{"video":false}',
      ),
    );

    expect(signal, isNotNull);
    expect(signal!.roomID, 'room-1');
    expect(signal.signalType, RtcSignalType.invite);
    expect(signal.fromUserID, 'user-b');
    expect(signal.event, 'rtc_invite');
    expect(signal.isInvite, isTrue);
    expect(signal.dataJson['video'], isFalse);
  });

  test('1004 push dispatches to the listener and the public stream', () async {
    final channel = ZimSdkMethodChannel();
    final received = <RtcSignal>[];
    await channel.invokeMethod('setRtcSignalListener', {
      'ManagerName': 'imManager',
      'listener': OnRtcSignalListener(onRtcSignal: received.add),
    });

    final streamed = channel.rtcSignalStream.first;
    await channel.handlePush({
      'reqIdentifier': 1004,
      'data': _signalFrame(
        roomID: 'room-1',
        signalType: RtcSignalType.cancel,
        fromUserID: 'user-b',
      ),
    });

    expect(received, hasLength(1));
    expect(received.single.roomID, 'room-1');
    expect(received.single.isCancel, isTrue);
    expect((await streamed).signalType, RtcSignalType.cancel);
  });

  test('legacy bare rtc_invite frame is surfaced', () async {
    final channel = ZimSdkMethodChannel();
    final received = <RtcSignal>[];
    channel.invokeMethod('setRtcSignalListener', {
      'ManagerName': 'imManager',
      'listener': OnRtcSignalListener(onRtcSignal: received.add),
    });
    await Future<void>.delayed(Duration.zero);

    await channel.handlePush({'event': 'rtc_invite', 'roomID': 'room-2'});

    expect(received, hasLength(1));
    expect(received.single.roomID, 'room-2');
    expect(received.single.event, 'rtc_invite');
    expect(received.single.isInvite, isTrue);

    await channel.invokeMethod('removeRtcSignalListener', {
      'ManagerName': 'imManager',
    });
    await channel.handlePush({'event': 'rtc_invite', 'roomID': 'room-3'});
    expect(received, hasLength(1));
  });

  test('rtc business notification (2001) is surfaced without chat delivery',
      () async {
    final channel = ZimSdkMethodChannel();
    final received = <RtcSignal>[];
    final chat = <Message>[];
    await channel.invokeMethod('setRtcSignalListener', {
      'ManagerName': 'imManager',
      'listener': OnRtcSignalListener(onRtcSignal: received.add),
    });
    final advanced = OnAdvancedMsgListener();
    advanced.onRecvNewMessage = chat.add;
    await channel.invokeMethod('setAdvancedMsgListener', {
      'ManagerName': 'messageManager',
      'listener': advanced,
    });

    await channel.handlePush({
      'reqIdentifier': 2001,
      'data': base64Encode(_msgData(
        sendID: 'system',
        content:
            '{"event":"rtc_room_finished","roomID":"room-1","userID":"u2"}',
      )),
    });

    expect(received, hasLength(1));
    expect(received.single.roomID, 'room-1');
    expect(received.single.fromUserID, 'u2');
    expect(received.single.isHangUp, isTrue);
    expect(chat, isEmpty);
  });

  test(
      'rtc group reject tip (rtc_rejected 2001) is surfaced without chat delivery',
      () async {
    final channel = ZimSdkMethodChannel();
    final received = <RtcSignal>[];
    final chat = <Message>[];
    await channel.invokeMethod('setRtcSignalListener', {
      'ManagerName': 'imManager',
      'listener': OnRtcSignalListener(onRtcSignal: received.add),
    });
    final advanced = OnAdvancedMsgListener();
    advanced.onRecvNewMessage = chat.add;
    await channel.invokeMethod('setAdvancedMsgListener', {
      'ManagerName': 'messageManager',
      'listener': advanced,
    });

    await channel.handlePush({
      'reqIdentifier': 2001,
      'data': base64Encode(_msgData(
        sendID: 'system',
        content: '{"event":"rtc_rejected","roomID":"room-1",'
            '"userID":"user-b","meetingName":"Team call"}',
      )),
    });

    expect(received, hasLength(1));
    expect(received.single.roomID, 'room-1');
    expect(received.single.fromUserID, 'user-b');
    expect(received.single.event, 'rtc_rejected');
    expect(received.single.isRejectedTip, isTrue);
    // Non-terminal: it must not be treated as a 1:1 reject/hangup.
    expect(received.single.isReject, isFalse);
    expect(received.single.isEnding, isFalse);
    expect(received.single.dataJson['meetingName'], 'Team call');
    expect(chat, isEmpty);
  });

  test('malformed 1004 payload is ignored', () async {
    final channel = ZimSdkMethodChannel();
    final received = <RtcSignal>[];
    await channel.invokeMethod('setRtcSignalListener', {
      'ManagerName': 'imManager',
      'listener': OnRtcSignalListener(onRtcSignal: received.add),
    });

    await channel.handlePush({'reqIdentifier': 1004, 'data': 'not-base64'});
    expect(received, isEmpty);
  });
}
