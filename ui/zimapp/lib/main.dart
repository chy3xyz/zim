import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bugly/flutter_bugly.dart';
import 'package:zim_common/zim_common.dart';

import 'app.dart';

void main() {
  // Bugly is native-only and reads dart:io Platform during initialization.
  if (kIsWeb) {
    Config.init(() => runApp(const ChatApp()));
    return;
  }

  // Bugly uploads native crash reports over HTTPS. Debug/profile builds often
  // run on emulators without Google Play services, where uploads fail noisily
  // and bury real logs. Local error logging still runs below; keep the full
  // Bugly integration for release builds only (see docs/bugly.md).
  if (kReleaseMode) {
    FlutterBugly.postCatchedException(() {
      FlutterError.onError = (FlutterErrorDetails details) {
        FlutterError.presentError(details);
        Logger.print(
            'FlutterError: ${details.exception.toString()}, ${details.stack.toString()}');
        // Upload to Bugly
        FlutterBugly.uploadException(
          type: details.exception.runtimeType.toString(),
          message: details.exception.toString(),
          detail: details.stack.toString(),
        );
      };

      Config.init(() => runApp(const ChatApp()));

      // Initialize Bugly
      FlutterBugly.init(
        androidAppId: "6ab9a7f158", // Replace with actual Bugly Android App ID
        iOSAppId: "2216e23c69", // Replace with actual Bugly iOS App ID
      );
    });
  } else {
    // Debug/profile: log locally, never initialize the native Bugly SDK.
    FlutterError.onError = (FlutterErrorDetails details) {
      FlutterError.presentError(details);
      Logger.print(
          'FlutterError: ${details.exception.toString()}, ${details.stack.toString()}');
    };
    Config.init(() => runApp(const ChatApp()));
  }

  // Additional error handler for uncaught async errors
  runZonedGuarded(() {}, (error, stackTrace) {
    Logger.print('FlutterError: ${error.toString()}, ${stackTrace.toString()}');
    // Upload to Bugly (release builds only; see above)
    if (kReleaseMode) {
      FlutterBugly.uploadException(
        type: error.runtimeType.toString(),
        message: error.toString(),
        detail: stackTrace.toString(),
      );
    }
  });
}
