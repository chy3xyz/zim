// Firebase configuration stub — contains NO project credentials.
//
// The original file shipped the upstream demo project's keys. They have been
// removed; this stub is safe to commit. FCM stays disabled until real values
// are provided.
//
// Provide values in one of two ways:
//
//  1. Preferred: pass --dart-define values at build time (see
//     docs/firebase-setup.md for the full list):
//
//       flutter run \
//         --dart-define=FIREBASE_API_KEY=... \
//         --dart-define=FIREBASE_ANDROID_APP_ID=... \
//         --dart-define=FIREBASE_IOS_APP_ID=... \
//         --dart-define=FIREBASE_MESSAGING_SENDER_ID=... \
//         --dart-define=FIREBASE_PROJECT_ID=...
//
//  2. Locally replace the constants below (never commit real values; this
//     path is listed in .gitignore and can be marked
//     `git update-index --skip-worktree` while iterating).
//
// When the required values for the running platform are missing,
// [DefaultFirebaseOptions.isConfigured] is false, [currentPlatform] is null,
// and the app keeps running without Firebase/FCM (see
// `FCMPushService.initialize`).
import 'package:firebase_core/firebase_core.dart' show FirebaseOptions;
import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, kIsWeb;

/// Default [FirebaseOptions] for the current platform, built from
/// `--dart-define` values. This class never throws for an unconfigured build;
/// callers must check [isConfigured] (or null-check [currentPlatform]).
class DefaultFirebaseOptions {
  DefaultFirebaseOptions._();

  // Shared values (a single Firebase project used by both platforms).
  static const String _fallbackApiKey =
      String.fromEnvironment('FIREBASE_API_KEY');
  static const String _messagingSenderId =
      String.fromEnvironment('FIREBASE_MESSAGING_SENDER_ID');
  static const String _projectId =
      String.fromEnvironment('FIREBASE_PROJECT_ID');
  static const String _storageBucket =
      String.fromEnvironment('FIREBASE_STORAGE_BUCKET');

  // Android-specific values (override the shared API key when needed).
  static const String _androidApiKey = String.fromEnvironment(
    'FIREBASE_ANDROID_API_KEY',
    defaultValue: _fallbackApiKey,
  );
  static const String _androidAppId =
      String.fromEnvironment('FIREBASE_ANDROID_APP_ID');

  // iOS-specific values (override the shared API key when needed).
  static const String _iosApiKey = String.fromEnvironment(
    'FIREBASE_IOS_API_KEY',
    defaultValue: _fallbackApiKey,
  );
  static const String _iosAppId = String.fromEnvironment('FIREBASE_IOS_APP_ID');
  static const String _iosBundleId =
      String.fromEnvironment('FIREBASE_IOS_BUNDLE_ID');

  /// True when [currentPlatform] resolves to a complete options object.
  ///
  /// False on web/desktop, and false for any platform whose required values
  /// were not injected.
  static bool get isConfigured => currentPlatform != null;

  /// Options for the running platform, or null when Firebase is not
  /// configured for it. Never throws.
  static FirebaseOptions? get currentPlatform {
    if (kIsWeb) return null;
    switch (defaultTargetPlatform) {
      case TargetPlatform.android:
        return android;
      case TargetPlatform.iOS:
        return ios;
      case TargetPlatform.macOS:
      case TargetPlatform.windows:
      case TargetPlatform.linux:
      case TargetPlatform.fuchsia:
        return null;
    }
  }

  static FirebaseOptions? get android => _build(
        apiKey: _androidApiKey,
        appId: _androidAppId,
        messagingSenderId: _messagingSenderId,
        projectId: _projectId,
        storageBucket: _storageBucket,
      );

  static FirebaseOptions? get ios => _build(
        apiKey: _iosApiKey,
        appId: _iosAppId,
        messagingSenderId: _messagingSenderId,
        projectId: _projectId,
        storageBucket: _storageBucket,
        iosBundleId: _iosBundleId,
      );

  static FirebaseOptions? _build({
    required String apiKey,
    required String appId,
    required String messagingSenderId,
    required String projectId,
    String? storageBucket,
    String? iosBundleId,
  }) {
    if (apiKey.isEmpty ||
        appId.isEmpty ||
        messagingSenderId.isEmpty ||
        projectId.isEmpty) {
      return null;
    }
    return FirebaseOptions(
      apiKey: apiKey,
      appId: appId,
      messagingSenderId: messagingSenderId,
      projectId: projectId,
      storageBucket:
          storageBucket == null || storageBucket.isEmpty ? null : storageBucket,
      iosBundleId:
          iosBundleId == null || iosBundleId.isEmpty ? null : iosBundleId,
    );
  }
}
