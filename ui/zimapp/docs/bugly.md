# Bugly crash reporting

`lib/main.dart` integrates [flutter_bugly](https://pub.dev/packages/flutter_bugly)
for native crash/caught-exception uploads.

## Build-mode policy

| Mode | Bugly native SDK | Error logging |
|------|------------------|---------------|
| `debug` | **not initialized** | `FlutterError.onError` + `Logger.print` |
| `profile` | **not initialized** | `FlutterError.onError` + `Logger.print` |
| `release` | initialized (`FlutterBugly.init`, app ids in `main.dart`) | local log + `FlutterBugly.uploadException` |

The guard is `kReleaseMode` from `package:flutter/foundation.dart`. Debug and
profile builds are where emulators/simulators usually run without Google Play
services: Bugly's native SDK then retries HTTPS uploads and floods logcat
(`Bugly: upload failed`, network errors) even though the exception was already
handled locally. Release builds keep the original behavior, including
`postCatchedException` and both `uploadException` call sites.

## Notes

- The `flutter_bugly` plugin stays in `pubspec.yaml` and the native projects; it
  is still registered, but the Dart side never calls `FlutterBugly.init` outside
  release builds.
- Web is handled before the mode check (`kIsWeb`), since Bugly is native-only.
- To verify: `flutter run` (debug) should not log `Bugly init` / upload errors;
  `flutter run --release` should initialize Bugly as before.
