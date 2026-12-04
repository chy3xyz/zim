import 'package:flutter/material.dart';

/// Brand + semantic colour tokens for the ZIM design system.
///
/// Keep raw colour values here (and only here) so light/dark themes,
/// gradients and shared components stay in sync. Widgets should prefer
/// [ColorScheme] / [AppColors] over hard-coded hex values.
class AppColors {
  AppColors._();

  // Brand -----------------------------------------------------------------
  static const Color brand = Color(0xFF0089FF);
  static const Color brandStrong = Color(0xFF0068E6);
  static const Color brandSoft = Color(0xFF4FA9FF);
  static const Color brandDeep = Color(0xFF004FC4);

  /// Secondary brand hue used only in the signature gradient.
  static const Color accent = Color(0xFF6A5CFF);
  static const Color accentSoft = Color(0xFF9D8BFF);

  // Light surfaces --------------------------------------------------------
  static const Color lightBackground = Color(0xFFF5F7FB);
  static const Color lightSurface = Color(0xFFFFFFFF);
  static const Color lightSurfaceMuted = Color(0xFFF0F3F9);
  static const Color lightBorder = Color(0xFFE6EAF2);
  static const Color lightTextPrimary = Color(0xFF0C1C33);
  static const Color lightTextSecondary = Color(0xFF5D6B82);
  static const Color lightTextTertiary = Color(0xFF8E9AB0);

  // Dark surfaces ---------------------------------------------------------
  static const Color darkBackground = Color(0xFF0E1116);
  static const Color darkSurface = Color(0xFF191D24);
  static const Color darkSurfaceMuted = Color(0xFF232833);
  static const Color darkBorder = Color(0xFF2E3542);
  static const Color darkTextPrimary = Color(0xFFF2F5FA);
  static const Color darkTextSecondary = Color(0xFFB4BDCC);
  static const Color darkTextTertiary = Color(0xFF8792A6);

  // Semantic --------------------------------------------------------------
  static const Color success = Color(0xFF12B76A);
  static const Color warning = Color(0xFFF79009);
  static const Color danger = Color(0xFFF04438);

  /// Solid destructive fill, dark enough for white 14-16sp labels (AA).
  static const Color dangerStrong = Color(0xFFC4281C);
  static const Color dangerSoft = Color(0xFFFFE4E1);
  static const Color online = Color(0xFF18E875);
  static const Color away = Color(0xFFFFB300);

  /// Legacy OpenIM red, darkened slightly so white 10-12sp badge labels keep
  /// a >=4.5:1 contrast ratio.
  static const Color unread = Color(0xFFE02B20);
}

/// Signature gradients. Use [brand] for primary actions / small highlights,
/// [aurora] only for splash+auth backdrops, and [surfaceGlow] for very subtle
/// card top-lighting. Gradient stops used behind white text are deep enough
/// to meet WCAG AA (>=4.5:1) for body-size labels.
class AppGradients {
  AppGradients._();

  static const LinearGradient brand = LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: [Color(0xFF0A6FD8), Color(0xFF0050A0)],
  );

  static const LinearGradient brandVivid = LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: [Color(0xFF0C84ED), Color(0xFF5A4AE0)],
  );

  static const LinearGradient aurora = LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: [Color(0xFF0089FF), Color(0xFF6A5CFF), Color(0xFF23C6C8)],
    stops: [0.0, 0.58, 1.0],
  );

  static const LinearGradient surfaceGlow = LinearGradient(
    begin: Alignment.topCenter,
    end: Alignment.bottomCenter,
    colors: [Color(0x140089FF), Color(0x000089FF)],
  );

  static const LinearGradient online = LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: [Color(0xFF23E57E), Color(0xFF12B76A)],
  );

  static const LinearGradient danger = LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: [Color(0xFFFF6A5C), Color(0xFFE5352A)],
  );
}

/// 4pt spacing scale. Use [gap] helpers instead of ad-hoc `SizedBox`es in new
/// code so rhythm stays consistent across screens.
class AppSpacing {
  AppSpacing._();

  static const double xxs = 4;
  static const double xs = 8;
  static const double sm = 12;
  static const double md = 16;
  static const double lg = 24;
  static const double xl = 32;
  static const double xxl = 48;

  static const SizedBox gapXs = SizedBox(height: xs, width: xs);
  static const SizedBox gapSm = SizedBox(height: sm, width: sm);
  static const SizedBox gapMd = SizedBox(height: md, width: md);
  static const SizedBox gapLg = SizedBox(height: lg, width: lg);
  static const SizedBox gapXl = SizedBox(height: xl, width: xl);

  static const EdgeInsets page = EdgeInsets.symmetric(horizontal: md);
  static const EdgeInsets card = EdgeInsets.all(md);
}

/// Corner radii scale (8 / 12 / 16 / 24 + pill).
class AppRadii {
  AppRadii._();

  static const double xs = 6;
  static const double sm = 8;
  static const double md = 12;
  static const double lg = 16;
  static const double xl = 24;
  static const double pill = 999;

  static const BorderRadius smAll = BorderRadius.all(Radius.circular(sm));
  static const BorderRadius mdAll = BorderRadius.all(Radius.circular(md));
  static const BorderRadius lgAll = BorderRadius.all(Radius.circular(lg));
  static const BorderRadius xlAll = BorderRadius.all(Radius.circular(xl));

  /// Chat bubble radius with one "tail" corner.
  static BorderRadius bubble({required bool outgoing}) => BorderRadius.only(
        topLeft: const Radius.circular(lg),
        topRight: const Radius.circular(lg),
        bottomLeft: Radius.circular(outgoing ? lg : 6),
        bottomRight: Radius.circular(outgoing ? 6 : lg),
      );
}

/// Elevation / shadow tokens. Material 3 favours tinted, low-contrast shadows.
class AppShadows {
  AppShadows._();

  static List<BoxShadow> get card => const [
        BoxShadow(
          color: Color(0x0A0C1C33),
          blurRadius: 18,
          offset: Offset(0, 6),
        ),
        BoxShadow(
          color: Color(0x050C1C33),
          blurRadius: 3,
          offset: Offset(0, 1),
        ),
      ];

  static List<BoxShadow> get floating => const [
        BoxShadow(
          color: Color(0x1A0C1C33),
          blurRadius: 28,
          offset: Offset(0, 12),
        ),
      ];

  static List<BoxShadow> brand({double alpha = 0.28}) => [
        BoxShadow(
          color: AppColors.brand.withValues(alpha: alpha),
          blurRadius: 20,
          offset: const Offset(0, 10),
        ),
      ];

  static List<BoxShadow> get darkCard => const [
        BoxShadow(
          color: Color(0x66000000),
          blurRadius: 18,
          offset: Offset(0, 6),
        ),
      ];
}

/// Typographic scale. Values are logical pixels and intentionally unscaled:
/// the app wraps everything in ScreenUtilInit, so shared components use
/// [Theme.of] text styles (which respect the user's text scale).
class AppTypography {
  AppTypography._();

  static const TextStyle display = TextStyle(
    fontSize: 34,
    height: 1.15,
    fontWeight: FontWeight.w700,
    letterSpacing: -0.5,
  );
  static const TextStyle headline = TextStyle(
    fontSize: 24,
    height: 1.2,
    fontWeight: FontWeight.w700,
    letterSpacing: -0.3,
  );
  static const TextStyle title = TextStyle(
    fontSize: 20,
    height: 1.25,
    fontWeight: FontWeight.w600,
  );
  static const TextStyle subtitle = TextStyle(
    fontSize: 16,
    height: 1.35,
    fontWeight: FontWeight.w600,
  );
  static const TextStyle body = TextStyle(
    fontSize: 15,
    height: 1.45,
    fontWeight: FontWeight.w400,
  );
  static const TextStyle bodySmall = TextStyle(
    fontSize: 13,
    height: 1.4,
    fontWeight: FontWeight.w400,
  );
  static const TextStyle caption = TextStyle(
    fontSize: 12,
    height: 1.35,
    fontWeight: FontWeight.w500,
  );
  static const TextStyle overline = TextStyle(
    fontSize: 11,
    height: 1.3,
    fontWeight: FontWeight.w600,
    letterSpacing: 0.6,
  );
  static const TextStyle button = TextStyle(
    fontSize: 16,
    height: 1.1,
    fontWeight: FontWeight.w600,
    letterSpacing: 0.1,
  );
}

/// Motion tokens. Durations are short by design (<300ms for entrances) so the
/// UI feels quick; all consumers must zero them when
/// `MediaQuery.disableAnimations` is true (see `AppMotion`).
class AppDurations {
  AppDurations._();

  static const Duration instant = Duration(milliseconds: 90);
  static const Duration fast = Duration(milliseconds: 140);
  static const Duration base = Duration(milliseconds: 200);
  static const Duration slow = Duration(milliseconds: 280);
  static const Duration page = Duration(milliseconds: 240);
  static const Duration stagger = Duration(milliseconds: 32);
  static const Duration splash = Duration(milliseconds: 900);
}

class AppCurves {
  AppCurves._();

  static const Curve standard = Curves.easeOutCubic;
  static const Curve emphasized = Curves.easeOutQuint;
  static const Curve exit = Curves.easeInCubic;
  static const Curve spring = Curves.easeOutBack;
}

/// Minimum interactive target (Material accessibility guidance).
const double kMinTapTarget = 44;
