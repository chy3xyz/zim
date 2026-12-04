import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../theme/app_tokens.dart';

/// Presence states rendered by [AppAvatar].
enum AppPresence { online, away, busy, offline }

/// A polished avatar used across the design system.
///
/// - Deterministic brand gradients for initials (no more flat blue squares).
/// - Network image with decode-size hints (`cacheWidth`) for list performance.
/// - Optional presence dot and group icon.
/// - Optional [heroTag] (Hero animation) and semantics label.
class AppAvatar extends StatelessWidget {
  const AppAvatar({
    super.key,
    this.size = 48,
    this.imageUrl,
    this.name,
    this.isGroup = false,
    this.presence,
    this.heroTag,
    this.onTap,
    this.onLongPress,
    this.semanticsLabel,
    this.borderRadius,
    this.border,
    this.showDefaultIcon = true,
  });

  final double size;
  final String? imageUrl;
  final String? name;
  final bool isGroup;
  final AppPresence? presence;
  final Object? heroTag;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final String? semanticsLabel;
  final BorderRadius? borderRadius;
  final BoxBorder? border;
  final bool showDefaultIcon;

  bool get _hasImage => imageUrl != null && imageUrl!.trim().isNotEmpty;

  String? get _initial {
    final value = name?.trim();
    if (value == null || value.isEmpty) return null;
    return value.substring(0, 1).toUpperCase();
  }

  Color get _seedColor {
    final value = name?.trim() ?? imageUrl ?? '';
    if (value.isEmpty) return AppColors.brand;
    var hash = 0;
    for (final code in value.codeUnits) {
      hash = (hash * 31 + code) & 0x7fffffff;
    }
    const palette = [
      AppColors.brand,
      AppColors.accent,
      Color(0xFF23B8C9),
      Color(0xFFF79009),
      Color(0xFF7A5AF8),
      Color(0xFF12B76A),
      Color(0xFFEE46BC),
    ];
    return palette[hash % palette.length];
  }

  /// Pick dark or light initials based on the fallback colour luminance so
  /// every avatar keeps readable contrast (white on orange fails AA).
  Color get _initialColor => _seedColor.computeLuminance() > 0.36
      ? const Color(0xFF0C1C33)
      : Colors.white;

  Gradient get _fallbackGradient {
    if (isGroup) return AppGradients.brandVivid;
    final seed = _seedColor;
    final hsl = HSLColor.fromColor(seed);
    final lighter = hsl
        .withLightness((hsl.lightness + 0.16).clamp(0.0, 1.0))
        .withSaturation((hsl.saturation + 0.06).clamp(0.0, 1.0))
        .toColor();
    return LinearGradient(
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
      colors: [lighter, seed],
    );
  }

  @override
  Widget build(BuildContext context) {
    final radius = borderRadius ??
        BorderRadius.circular(
          size >= 64 ? AppRadii.xl : (size >= 32 ? AppRadii.md : AppRadii.sm),
        );

    Widget avatar = RepaintBoundary(
      child: Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          borderRadius: radius,
          border: border,
          boxShadow: size >= 40
              ? [
                  BoxShadow(
                    color: _seedColor.withValues(alpha: 0.18),
                    blurRadius: 12,
                    offset: const Offset(0, 4),
                  ),
                ]
              : null,
        ),
        child: ClipRRect(
          borderRadius: radius,
          child: Stack(
            fit: StackFit.expand,
            children: [
              _buildFallback(context),
              if (_hasImage) _buildImage(context),
            ],
          ),
        ),
      ),
    );

    if (presence != null) {
      avatar = Stack(
        clipBehavior: Clip.none,
        children: [
          avatar,
          Positioned(
            right: -1,
            bottom: -1,
            child: _PresenceDot(
              presence: presence!,
              size: math.max(10, size * 0.24),
              borderColor: Theme.of(context).colorScheme.surface,
            ),
          ),
        ],
      );
    }

    if (heroTag != null) {
      avatar = Hero(tag: heroTag!, child: avatar);
    }

    if (onTap != null || onLongPress != null) {
      avatar = GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        onLongPress: onLongPress,
        child: avatar,
      );
    }

    final baseLabel = semanticsLabel ??
        (isGroup
            ? 'Group avatar'
            : (name == null || name!.isEmpty ? 'Avatar' : name!));
    final label = [
      baseLabel,
      if (presence != null) _presenceLabel(presence!),
    ].join(', ');
    return Semantics(
      image: true,
      label: label,
      excludeSemantics: true,
      child: avatar,
    );
  }

  Widget _buildFallback(BuildContext context) {
    if (isGroup) {
      return Container(
        decoration: BoxDecoration(gradient: _fallbackGradient),
        alignment: Alignment.center,
        child: Icon(
          Icons.groups_rounded,
          color: Colors.white.withValues(alpha: 0.95),
          size: size * 0.5,
        ),
      );
    }
    if (_initial == null && !showDefaultIcon) {
      return Container(decoration: BoxDecoration(gradient: _fallbackGradient));
    }
    return Container(
      decoration: BoxDecoration(gradient: _fallbackGradient),
      alignment: Alignment.center,
      child: _initial != null
          ? Text(
              _initial!,
              style: TextStyle(
                color: _initialColor,
                fontSize: size * 0.38,
                fontWeight: FontWeight.w600,
                height: 1,
              ),
            )
          : Icon(
              Icons.person_rounded,
              color: Colors.white.withValues(alpha: 0.92),
              size: size * 0.52,
            ),
    );
  }

  Widget _buildImage(BuildContext context) {
    final dpr = MediaQuery.maybeDevicePixelRatioOf(context) ?? 2.0;
    return Image.network(
      imageUrl!,
      fit: BoxFit.cover,
      cacheWidth: math.max(32, (size * dpr).round()),
      frameBuilder: (context, child, frame, wasSynchronouslyLoaded) {
        if (wasSynchronouslyLoaded || frame != null) {
          return AnimatedOpacity(
            opacity: 1,
            duration: AppDurations.base,
            child: child,
          );
        }
        return const SizedBox.shrink();
      },
      errorBuilder: (_, __, ___) => const SizedBox.shrink(),
    );
  }
}

String _presenceLabel(AppPresence presence) {
  switch (presence) {
    case AppPresence.online:
      return 'Online';
    case AppPresence.away:
      return 'Away';
    case AppPresence.busy:
      return 'Busy';
    case AppPresence.offline:
      return 'Offline';
  }
}

class _PresenceDot extends StatelessWidget {
  const _PresenceDot({
    required this.presence,
    required this.size,
    required this.borderColor,
  });

  final AppPresence presence;
  final double size;
  final Color borderColor;

  Color get _color {
    switch (presence) {
      case AppPresence.online:
        return AppColors.online;
      case AppPresence.away:
        return AppColors.away;
      case AppPresence.busy:
        return AppColors.danger;
      case AppPresence.offline:
        return AppColors.lightTextTertiary;
    }
  }

  @override
  Widget build(BuildContext context) {
    // The parent AppAvatar semantics label already announces presence; the
    // dot itself is decorative.
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: _color,
        shape: BoxShape.circle,
        border:
            Border.all(color: borderColor, width: math.max(1.5, size * 0.16)),
      ),
    );
  }
}

/// Overlapping avatar row used for group chats/member previews.
class AppAvatarStack extends StatelessWidget {
  const AppAvatarStack({
    super.key,
    required this.imageUrls,
    this.size = 40,
    this.maxVisible = 3,
    this.totalCount,
    this.overlap = 0.34,
    this.borderColor,
    this.semanticsLabel,
  });

  final List<String> imageUrls;
  final double size;
  final int maxVisible;
  final int? totalCount;
  final double overlap;
  final Color? borderColor;
  final String? semanticsLabel;

  @override
  Widget build(BuildContext context) {
    final visible = imageUrls.take(maxVisible).toList();
    final extra =
        math.max(0, (totalCount ?? imageUrls.length) - visible.length);
    final step = size * (1 - overlap);
    final width = visible.isEmpty ? size : step * (visible.length - 1) + size;

    return Semantics(
      label: semanticsLabel ?? 'Group avatar',
      image: true,
      excludeSemantics: true,
      child: SizedBox(
        width: width,
        height: size,
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            for (var i = 0; i < visible.length; i++)
              Positioned(
                left: step * i,
                child: Container(
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    border: Border.all(
                      color:
                          borderColor ?? Theme.of(context).colorScheme.surface,
                      width: 2,
                    ),
                  ),
                  child: AppAvatar(
                    size: size - 4,
                    imageUrl: visible[i],
                    borderRadius: BorderRadius.circular(AppRadii.pill),
                  ),
                ),
              ),
            if (extra > 0)
              Positioned(
                left: step * visible.length.clamp(0, maxVisible - 1),
                child: Container(
                  width: size,
                  height: size,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color:
                        Theme.of(context).colorScheme.surfaceContainerHighest,
                    shape: BoxShape.circle,
                    border: Border.all(
                      color:
                          borderColor ?? Theme.of(context).colorScheme.surface,
                      width: 2,
                    ),
                  ),
                  child: Text(
                    '+$extra',
                    style: TextStyle(
                      fontSize: size * 0.26,
                      fontWeight: FontWeight.w600,
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
