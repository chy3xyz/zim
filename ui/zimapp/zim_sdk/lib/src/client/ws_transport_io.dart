import 'package:web_socket_channel/io.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

WebSocketChannel connectZimWebSocket({
  required String url,
  required String userID,
  required String token,
  int? platformID,
}) {
  final base = Uri.parse(url);
  final uri = base.replace(queryParameters: {
    ...base.queryParameters,
    'sendID': userID,
    'token': token,
    if (platformID != null && platformID > 0) 'platformID': '$platformID',
  });
  return IOWebSocketChannel.connect(
    uri,
    headers: {'token': token},
    pingInterval: const Duration(seconds: 20),
  );
}
