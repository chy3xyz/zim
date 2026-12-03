import 'package:flutter_test/flutter_test.dart';
import 'package:zim_sdk/zim_sdk.dart';

void main() {
  test('shared http client keeps one base url and token header', () {
    final client = ZimHttpClient();
    client.init(baseUrl: 'http://127.0.0.1:10000/', token: 'im-token');
    expect(client.dio.options.baseUrl, 'http://127.0.0.1:10000');
    expect(client.dio.options.headers['token'], 'im-token');

    client.setToken('next-token');
    expect(client.dio.options.headers['token'], 'next-token');

    client.setToken(null);
    expect(client.dio.options.headers.containsKey('token'), isFalse);
  });
}
