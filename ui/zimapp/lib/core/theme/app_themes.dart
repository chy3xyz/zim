import 'package:flutter/material.dart';

import '../../theme/app_theme.dart';

/// Application theme configuration.
///
/// The actual design tokens + Material 3 construction live in `lib/theme/`
/// (`app_tokens.dart`, `app_theme.dart`). This facade is kept so existing
/// imports (`core/theme/app_themes.dart`) keep working.
class AppThemes {
  AppThemes._();

  /// Light theme
  static ThemeData get lightTheme => AppTheme.light;

  /// Dark theme
  static ThemeData get darkTheme => AppTheme.dark;
}
