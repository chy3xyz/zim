import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openim_common/openim_common.dart';
import 'package:zim_sdk/zim_sdk.dart';

void main() {
  test('login certificate never prints tokens', () {
    final cert = LoginCertificate.fromJson({
      'userID': 'u1',
      'imToken': 'im-secret-token',
      'chatToken': 'chat-secret-token',
    });

    final text = cert.toString();
    expect(text, contains('u1'));
    expect(text, isNot(contains('im-secret-token')));
    expect(text, isNot(contains('chat-secret-token')));
    expect(text, contains('<redacted>'));
  });

  test('utils delegates keep their public contract', () {
    expect(IMUtils.formatBytes(2048), '2.0 KB');
    expect(IMUtils.getMediaType('photo.PNG'), 'image/png');
    expect(IMUtils.getMediaType('voice.mp3'), 'audio/mpeg');
    expect(IMUtils.getMediaType('unknown.zzz'), isNull);
  });

  test('api service clears the shared token header', () {
    httpClient.setToken('stale-token');
    expect(httpClient.dio.options.headers['token'], 'stale-token');

    ApiService().clearToken();
    expect(httpClient.dio.options.headers.containsKey('token'), isFalse);
  });

  test('platform capabilities match the test host', () {
    expect(PlatformCaps.isWeb, kIsWeb);
    expect(PlatformCaps.isMobile, isFalse);
    expect(PlatformCaps.isDesktop, isTrue);
    expect(PlatformCaps.isAndroid, isFalse);
    expect(PlatformCaps.isIOS, isFalse);
  });
}
