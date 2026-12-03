import 'package:web_socket_channel/web_socket_channel.dart';

import 'ws_transport_stub.dart'
    if (dart.library.io) 'ws_transport_io.dart'
    if (dart.library.js_interop) 'ws_transport_web.dart' as impl;

/// Opens the zim WebSocket with a transport that matches the target platform.
///
/// Native platforms can pass the token as a header, while browsers must use
/// query parameters because the WebSocket API does not expose custom headers.
WebSocketChannel connectZimWebSocket({
  required String url,
  required String userID,
  required String token,
  int? platformID,
}) =>
    impl.connectZimWebSocket(
        url: url, userID: userID, token: token, platformID: platformID);
