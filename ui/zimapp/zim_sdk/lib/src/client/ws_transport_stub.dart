import 'package:web_socket_channel/web_socket_channel.dart';

WebSocketChannel connectZimWebSocket({
  required String url,
  required String userID,
  required String token,
  int? platformID,
}) =>
    throw UnsupportedError(
        'WebSocket transport is not supported on this platform');
