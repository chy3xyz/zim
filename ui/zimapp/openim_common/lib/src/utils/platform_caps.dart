import 'dart:io';

import 'package:flutter/foundation.dart';

/// Single source of truth for platform checks.
///
/// UI and feature code should use this instead of importing dart:io solely to
/// call `Platform.isX`. Web is checked first so a browser never touches the
/// unsupported dart:io Platform implementation.
class PlatformCaps {
  PlatformCaps._();

  static bool get isWeb => kIsWeb;
  static bool get isAndroid => !kIsWeb && Platform.isAndroid;
  static bool get isIOS => !kIsWeb && Platform.isIOS;
  static bool get isMacOS => !kIsWeb && Platform.isMacOS;
  static bool get isLinux => !kIsWeb && Platform.isLinux;
  static bool get isWindows => !kIsWeb && Platform.isWindows;
  static bool get isMobile => isAndroid || isIOS;
  static bool get isDesktop => isMacOS || isLinux || isWindows;
}
