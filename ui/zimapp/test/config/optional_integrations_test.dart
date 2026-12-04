// Optional integrations must fail open: no credentials -> feature disabled,
// no network / plugin calls, app keeps running.
import 'package:flutter_test/flutter_test.dart';
import 'package:openim_common/openim_common.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Pgyer update check', () {
    test('is disabled when credentials are not injected', () async {
      expect(Apis.pgyerApiKey, isEmpty);
      expect(Apis.pgyerAppKey, isEmpty);
      expect(Apis.pgyerConfigured, isFalse);

      // Must resolve locally (no HTTP) and signal "no update" with null.
      final info = await Apis.checkUpgradeV2();
      expect(info, isNull);
    });
  });

  group('Firebase / FCM', () {
    test('stub reports not configured and exposes no options', () {
      expect(DefaultFirebaseOptions.isConfigured, isFalse);
      expect(DefaultFirebaseOptions.currentPlatform, isNull);
      expect(DefaultFirebaseOptions.android, isNull);
      expect(DefaultFirebaseOptions.ios, isNull);
    });

    test('FCM service initialize/login/logout are no-ops when disabled',
        () async {
      final service = FCMPushService(
        const PushConfig(appID: '', appKey: '', appSecret: ''),
      );
      var tokenRefreshes = 0;

      await service.initialize();
      await service.login('user-1', onTokenRefresh: (_) {
        tokenRefreshes++;
      });
      await service.logout();
      await service.dispose();

      expect(tokenRefreshes, 0);
    });
  });
}
