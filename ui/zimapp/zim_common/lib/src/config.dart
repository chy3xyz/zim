import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:zim_sdk/zim_sdk.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:media_kit/media_kit.dart';
import 'package:zim_common/zim_common.dart';
import 'package:path_provider/path_provider.dart';

/// Config for the zim backend.
///
/// Public client-side identifiers (OAuth client IDs, map keys) are **not**
/// checked into the repository. Inject them at build time, for example:
///
/// ```bash
/// flutter run \
///   --dart-define=GOOGLE_ANDROID_CLIENT_ID=<reverse-client-id> \
///   --dart-define=GOOGLE_IOS_CLIENT_ID=<reverse-client-id> \
///   --dart-define=GITHUB_CLIENT_ID=<github-oauth-app-id>
/// ```
///
/// Empty values disable the corresponding integration; the app never falls
/// back to a demo credential.
class Config {
  Config._();

  static const double uiWidth = 375.0;
  static const double uiHeight = 812.0;
  static const double textScaleFactor = 1.0;

  static const String discoverPageUrl = String.fromEnvironment(
    'DISCOVER_PAGE_URL',
    // Fallback for the in-app workbench web view. Point it at this project's
    // own documentation; the app shows whatever the server returns in
    // `clientConfig.discoverPageURL` first, and this value is only the last
    // resort. Override with --dart-define=DISCOVER_PAGE_URL=...
    defaultValue: 'https://github.com/chy3xyz/zim/tree/main/docs',
  );
  static const String allowSendMsgNotFriend = '1';

  /// AMap (高德) web keys used by the location picker. Optional: when they are
  /// not injected (and not stored by the server-config page) the location
  /// picker is disabled instead of opening a broken web view.
  static const String defaultWebKey = String.fromEnvironment('AMAP_WEB_KEY');
  static String get webKey => DataSp.getWebKey() ?? defaultWebKey;
  static const String defaultWebServerKey =
      String.fromEnvironment('AMAP_WEB_SERVER_KEY');
  static String get webServerKey =>
      DataSp.getWebServerKey() ?? defaultWebServerKey;
  static bool get locationPickerConfigured =>
      webKey.isNotEmpty && webServerKey.isNotEmpty;
  static const String locationHost = 'http://location.xxx.xx';

  /// GitHub OAuth app client id. Empty = GitHub login disabled.
  static const String githubClientId =
      String.fromEnvironment('GITHUB_CLIENT_ID');

  /// Custom URL scheme registered by the native app for the GitHub callback.
  /// Override it together with the native manifest/plist if you use your own
  /// scheme; the default is the scheme used by this app's checked-in config.
  static const String githubCustomScheme = String.fromEnvironment(
    'GITHUB_OAUTH_SCHEME',
    defaultValue: 'io.github.login',
  );
  static String get githubRedirectUri =>
      githubLoginConfigured ? '$githubCustomScheme://oauth/callback' : '';
  static String get githubServerTokenEndpoint => appAuthUrl;
  static bool get githubLoginConfigured => githubClientId.isNotEmpty;

  /// Google OAuth client ids (Android/iOS). Empty = Google login disabled.
  static const String googleAndroidClientId =
      String.fromEnvironment('GOOGLE_ANDROID_CLIENT_ID');
  static const String googleIosClientId =
      String.fromEnvironment('GOOGLE_IOS_CLIENT_ID');

  static String get googleCurrentClientId =>
      PlatformCaps.isAndroid ? googleAndroidClientId : googleIosClientId;
  static String get googleAndroidRedirectUri =>
      _googleRedirectUri(googleAndroidClientId);
  static String get googleIosRedirectUri =>
      _googleRedirectUri(googleIosClientId);
  static String get googleCurrentRedirectUri =>
      PlatformCaps.isAndroid ? googleAndroidRedirectUri : googleIosRedirectUri;
  static bool get googleLoginConfigured => googleCurrentClientId.isNotEmpty;

  static String _googleRedirectUri(String clientId) => clientId.isEmpty
      ? ''
      : 'com.googleusercontent.apps.$clientId:/oauth2redirect';

  /// True when at least one third-party provider has credentials. The login
  /// page hides the whole third-party section otherwise.
  static bool get thirdPartyLoginConfigured =>
      googleLoginConfigured || githubLoginConfigured;

  /// Product deep-link prefixes embedded in friend / group QR codes.
  /// Both are registered natively (Android intent filter, iOS CFBundleURLTypes)
  /// under the `zim` scheme.
  static const String friendScheme = 'zim://addFriend/';
  static const String groupScheme = 'zim://joinGroup/';

  static final OfflinePushInfo offlinePushInfo = OfflinePushInfo(
    title: 'ZIM',
    desc: StrRes.offlineMessage,
    iOSBadgeCount: true,
    iOSPushSound: 'default',
  );

  static const PushType pushType = PushType.fcm;
  static const PushConfig pushConfig = PushConfig(
    appID: '',
    appKey: '',
    appSecret: '',
  );

  // ============================================
  // zim Backend Configuration
  // ============================================

  // Default to localhost for development
  // For Android Emulator: use 10.0.2.2
  // For iOS Simulator: use localhost
  // For Real Device: use your computer's IP

  /// Optional build-time host override (`--dart-define=ZIM_SERVER_HOST=...`).
  /// Accepts either a bare host (`10.0.2.2`) or a full base URL
  /// (`http://10.0.2.2:10000`). The Server Config page still takes precedence
  /// at runtime.
  static const String _hostOverride = String.fromEnvironment('ZIM_SERVER_HOST');

  /// Optional WebSocket override (`--dart-define=ZIM_WS_HOST=...`), e.g.
  /// `ws://10.0.2.2:10001`. Ignored when the Server Config page saved a value.
  static const String _wsOverride = String.fromEnvironment('ZIM_WS_HOST');

  static String get _defaultHost {
    if (_hostOverride.isNotEmpty) {
      final uri = Uri.tryParse(_hostOverride);
      if (uri != null && uri.hasScheme && uri.host.isNotEmpty) {
        return uri.host;
      }
      return _hostOverride;
    }
    if (kIsWeb) {
      return '127.0.0.1';
    }
    if (PlatformCaps.isAndroid) {
      // Android Emulator
      return '10.0.2.2';
    } else if (PlatformCaps.isIOS) {
      // iOS Simulator or Device
      // For real device, change this to your computer's IP
      return 'localhost';
    }
    return 'localhost';
  }

  static const String _ipRegex =
      r'((2[0-4]\d|25[0-5]|[01]?\d\d?)\.){3}(2[0-4]\d|25[0-5]|[01]?\d\d?)';
  static late String cachePath;

  static Future<void> init(VoidCallback runApp) async {
    WidgetsFlutterBinding.ensureInitialized();
    await _initializeServices();
    runApp();
    await _configureSystemUI();
  }

  static Future<void> _initializeServices() async {
    try {
      if (kIsWeb) {
        // path_provider/media_kit native backends are unavailable in browsers.
        cachePath = '';
        await DataSp.init();
        await Hive.initFlutter();
      } else {
        cachePath = '${(await getApplicationDocumentsDirectory()).path}/';

        await Future.wait<void>([
          DataSp.init(),
          Hive.initFlutter(cachePath),
        ]);

        MediaKit.ensureInitialized();
      }
      HttpUtil.init();
      ApiService().setBaseUrl(imApiUrl);
    } catch (e, stackTrace) {
      Logger.print('Initialization error: $e\n$stackTrace');
    }
  }

  static Future<void> _configureSystemUI() async {
    await SystemChrome.setPreferredOrientations([
      DeviceOrientation.portraitUp,
      DeviceOrientation.portraitDown,
    ]);

    final brightness =
        !kIsWeb && PlatformCaps.isAndroid ? Brightness.dark : Brightness.light;
    SystemChrome.setSystemUIOverlayStyle(SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      statusBarBrightness: brightness,
      statusBarIconBrightness: brightness,
    ));
  }

  static bool get _isIp => RegExp(_ipRegex).hasMatch(_defaultHost);

  static Map<String, dynamic>? _getServerConfig() {
    final server = DataSp.getServerConfig() as Map<String, dynamic>?;
    if (server != null) {
      Logger.print('Server config loaded: $server');
    }
    return server;
  }

  static String get serverIp => _getServerConfig()?['serverIP'] ?? _defaultHost;

  // ============================================
  // zim serves HTTP on :10000 and WebSocket on :10001
  // ============================================

  /// Auth URL - zim uses the same HTTP port for auth.
  static String get chatTokenUrl {
    final url = _getServerConfig()?['chatTokenUrl'];
    return url ?? 'http://$serverIp:10000';
  }

  /// App Auth URL - zim uses the same HTTP port.
  static String get appAuthUrl {
    final url = _getServerConfig()?['authUrl'];
    return url ?? 'http://$serverIp:10000';
  }

  /// IM API URL - Main API endpoint
  static String get imApiUrl {
    final url = _getServerConfig()?['apiUrl'];
    return url ?? 'http://$serverIp:10000';
  }

  /// IM WebSocket URL
  static String get imWsUrl {
    final url = _getServerConfig()?['wsUrl'];
    if (url != null) return url;
    if (_wsOverride.isNotEmpty) return _wsOverride;
    return 'ws://$serverIp:10001';
  }

  static int get logLevel {
    final level = _getServerConfig()?['logLevel'];
    return level != null ? int.parse(level) : 5;
  }

  /// Robot API URL - zim serves it on the same HTTP port
  static String get robotApiUrl {
    final url = _getServerConfig()?['robotApiUrl'];
    return url ?? 'http://$serverIp:10000';
  }
}
