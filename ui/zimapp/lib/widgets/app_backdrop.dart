import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../theme/app_motion.dart';
import '../theme/app_tokens.dart';

/// Ambient brand background for splash/auth screens.
///
/// A soft tinted base with two slowly drifting radial glows. Runs on a single
/// controller and is wrapped in a RepaintBoundary; frozen when reduce-motion
/// is enabled.
class AppBrandBackdrop extends StatefulWidget {
  const AppBrandBackdrop({
    super.key,
    required this.child,
    this.animate = true,
    this.showGlow = true,
  });

  final Widget child;
  final bool animate;
  final bool showGlow;

  @override
  State<AppBrandBackdrop> createState() => _AppBrandBackdropState();
}

class _AppBrandBackdropState extends State<AppBrandBackdrop>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller =
      AnimationController(vsync: this, duration: const Duration(seconds: 14));

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && widget.animate && AppMotion.enabled(context)) {
        _controller.repeat(reverse: true);
      }
    });
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final base = isDark
        ? const LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [Color(0xFF0A1424), Color(0xFF0E1116)],
          )
        : const LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [Color(0xFFEAF4FF), Color(0xFFF8FBFF)],
          );

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: isDark
          ? SystemUiOverlayStyle.light.copyWith(
              statusBarColor: Colors.transparent,
              systemNavigationBarColor: const Color(0xFF0E1116),
            )
          : SystemUiOverlayStyle.dark.copyWith(
              statusBarColor: Colors.transparent,
              systemNavigationBarColor: const Color(0xFFF8FBFF),
            ),
      child: RepaintBoundary(
        child: DecoratedBox(
          decoration: BoxDecoration(gradient: base),
          child: Stack(
            fit: StackFit.expand,
            children: [
              if (widget.showGlow)
                AnimatedBuilder(
                  animation: _controller,
                  builder: (context, child) {
                    final t = _controller.value;
                    final drift = math.sin(t * math.pi * 2);
                    return Stack(
                      fit: StackFit.expand,
                      children: [
                        Positioned(
                          top: -140 + drift * 12,
                          right: -100,
                          child: _Glow(
                            size: 340,
                            color: AppColors.brand.withValues(
                              alpha: isDark ? 0.22 : 0.16,
                            ),
                          ),
                        ),
                        Positioned(
                          bottom: -160 - drift * 10,
                          left: -120,
                          child: _Glow(
                            size: 360,
                            color: AppColors.accent.withValues(
                              alpha: isDark ? 0.18 : 0.12,
                            ),
                          ),
                        ),
                        Positioned(
                          top: 240 + drift * 16,
                          left: 40,
                          child: _Glow(
                            size: 160,
                            color: const Color(0xFF23C6C8).withValues(
                              alpha: isDark ? 0.10 : 0.08,
                            ),
                          ),
                        ),
                      ],
                    );
                  },
                ),
              widget.child,
            ],
          ),
        ),
      ),
    );
  }
}

class _Glow extends StatelessWidget {
  const _Glow({required this.size, required this.color});

  final double size;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        gradient: RadialGradient(
          colors: [color, color.withValues(alpha: 0)],
          stops: const [0.0, 1.0],
        ),
      ),
    );
  }
}

/// A compact brand mark (gradient rounded square + glyph) used by splash and
/// auth headers. The glow/shadow stay subtle so it reads well in both themes.
class AppBrandMark extends StatelessWidget {
  const AppBrandMark({
    super.key,
    this.size = 84,
    this.icon = Icons.forum_rounded,
    this.borderRadius,
    this.heroTag,
  });

  final double size;
  final IconData icon;
  final BorderRadius? borderRadius;
  final Object? heroTag;

  @override
  Widget build(BuildContext context) {
    final radius = borderRadius ??
        BorderRadius.circular(size >= 72 ? AppRadii.xl : AppRadii.lg);
    Widget mark = Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        gradient: AppGradients.brandVivid,
        borderRadius: radius,
        boxShadow: [
          BoxShadow(
            color: AppColors.brand.withValues(alpha: 0.34),
            blurRadius: 28,
            offset: const Offset(0, 12),
          ),
          BoxShadow(
            color: AppColors.accent.withValues(alpha: 0.18),
            blurRadius: 40,
            offset: const Offset(0, 20),
          ),
        ],
      ),
      child: Stack(
        children: [
          Positioned(
            top: -size * 0.16,
            right: -size * 0.16,
            child: Container(
              width: size * 0.62,
              height: size * 0.62,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: Colors.white.withValues(alpha: 0.16),
              ),
            ),
          ),
          Center(
            child: Icon(
              icon,
              size: size * 0.44,
              color: Colors.white,
            ),
          ),
        ],
      ),
    );
    if (heroTag != null) {
      mark = Hero(tag: heroTag!, child: mark);
    }
    return Semantics(label: 'ZIM', image: true, child: mark);
  }
}
