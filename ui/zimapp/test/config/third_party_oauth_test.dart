// Third-party login must be opt-in: no demo OAuth client IDs are compiled in,
// and the login page hides providers that were not configured at build time.
import 'package:flutter/material.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openim/utils/auth/services/oauth_service_factory.dart';
import 'package:openim/utils/auth/third_party_login_widget.dart';
import 'package:openim_common/openim_common.dart';

ThirdPartyLoginConfig _emptyConfig() => ThirdPartyLoginConfig.conditional(
      googleClientId: '',
      googleRedirectUri: '',
      githubClientId: '',
      githubRedirectUri: '',
      githubCustomScheme: 'io.github.login',
    );

Widget _wrap(Widget child) => ScreenUtilInit(
      designSize: const Size(375, 812),
      minTextAdapt: true,
      builder: (_, __) => MaterialApp(home: Scaffold(body: child)),
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('client credentials', () {
    test('no OpenIM demo OAuth or map keys are compiled in', () {
      expect(Config.googleAndroidClientId, isEmpty);
      expect(Config.googleIosClientId, isEmpty);
      expect(Config.githubClientId, isEmpty);
      expect(Config.googleLoginConfigured, isFalse);
      expect(Config.githubLoginConfigured, isFalse);
      expect(Config.thirdPartyLoginConfigured, isFalse);
      expect(Config.githubRedirectUri, isEmpty);
      expect(Config.defaultWebKey, isEmpty);
      expect(Config.defaultWebServerKey, isEmpty);
      expect(Config.locationPickerConfigured, isFalse);
    });
  });

  group('ThirdPartyLoginConfig.conditional', () {
    test('omits providers without credentials', () {
      final config = _emptyConfig();
      expect(config.hasProviders, isFalse);
      expect(config.googleConfig, isNull);
      expect(config.githubSecureConfig, isNull);
    });

    test('keeps the providers that have credentials', () {
      final config = ThirdPartyLoginConfig.conditional(
        googleClientId: 'android-client-id',
        googleRedirectUri: 'com.googleusercontent.apps.x:/oauth2redirect',
        githubClientId: '',
        githubRedirectUri: '',
        githubCustomScheme: 'io.github.login',
      );
      expect(config.hasProviders, isTrue);
      expect(config.googleConfig?.isValid(), isTrue);
      expect(config.githubSecureConfig, isNull);
    });

    test('unconfigured providers have a clear unavailable reason', () {
      final config = _emptyConfig();
      expect(
        thirdPartyLoginUnavailableReason(OAuthProvider.google, config),
        isNotEmpty,
      );
      expect(
        thirdPartyLoginUnavailableReason(OAuthProvider.githubSecure, config),
        isNotEmpty,
      );
      expect(
        thirdPartyLoginUnavailableReason(OAuthProvider.google, null),
        isNotEmpty,
      );
    });

    test('configured providers have no reason to be disabled', () {
      final config = ThirdPartyLoginConfig.conditional(
        googleClientId: 'android-client-id',
        googleRedirectUri: 'com.googleusercontent.apps.x:/oauth2redirect',
        githubClientId: '',
        githubRedirectUri: '',
        githubCustomScheme: 'io.github.login',
      );
      expect(
        thirdPartyLoginUnavailableReason(OAuthProvider.google, config),
        isNull,
      );
    });
  });

  group('ThirdPartyLoginWidget disabled path', () {
    testWidgets('renders nothing without config or global services',
        (tester) async {
      await tester.pumpWidget(
        _wrap(const ThirdPartyLoginWidget()),
      );

      expect(find.byType(InkWell), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('renders nothing when no provider is configured',
        (tester) async {
      await tester.pumpWidget(
        _wrap(ThirdPartyLoginWidget(config: _emptyConfig())),
      );

      expect(find.byType(InkWell), findsNothing);
      expect(find.text(StrRes.thirdPartyLoginNotConfigured), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('can show an inline notice instead of buttons', (tester) async {
      await tester.pumpWidget(
        _wrap(ThirdPartyLoginWidget(
          config: _emptyConfig(),
          showUnconfiguredNotice: true,
        )),
      );

      expect(find.text(StrRes.thirdPartyLoginNotConfigured), findsOneWidget);
      expect(find.byType(InkWell), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('does not render a configured-provider button when absent',
        (tester) async {
      await tester.pumpWidget(
        _wrap(ThirdPartyLoginWidget(
          config: ThirdPartyLoginConfig.conditional(
            googleClientId: '',
            googleRedirectUri: '',
            githubClientId: 'github-client',
            githubRedirectUri: 'io.github.login://oauth/callback',
            githubCustomScheme: 'io.github.login',
          ),
          enabledProviders: const [
            OAuthProvider.google,
            OAuthProvider.githubSecure,
          ],
        )),
      );

      // GitHub is configured, so the section renders; Google must be filtered
      // out even though it is in enabledProviders (one button, not two).
      expect(find.byType(InkWell), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
