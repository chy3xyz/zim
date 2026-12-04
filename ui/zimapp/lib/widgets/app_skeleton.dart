import 'package:flutter/material.dart';

import '../theme/app_motion.dart';
import '../theme/app_tokens.dart';

/// Shimmer scope. One animation controller per list (not per box) keeps the
/// loading state cheap; respects `MediaQuery.disableAnimations`.
class AppSkeleton extends StatefulWidget {
  const AppSkeleton({super.key, required this.child});

  final Widget child;

  @override
  State<AppSkeleton> createState() => _AppSkeletonState();
}

class _AppSkeletonState extends State<AppSkeleton>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
      vsync: this, duration: const Duration(milliseconds: 1300));

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (AppMotion.enabled(context)) _controller.repeat();
    });
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return RepaintBoundary(
      child: _SkeletonScope(animation: _controller, child: widget.child),
    );
  }
}

class _SkeletonScope extends InheritedNotifier<Animation<double>> {
  const _SkeletonScope({
    required Animation<double> animation,
    required super.child,
  }) : super(notifier: animation);

  static Animation<double>? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_SkeletonScope>()?.notifier;
}

/// Base shimmering block.
class AppSkeletonBox extends StatelessWidget {
  const AppSkeletonBox({
    super.key,
    this.width,
    this.height = 12,
    this.radius = AppRadii.sm,
    this.shape = BoxShape.rectangle,
  });

  final double? width;
  final double height;
  final double radius;
  final BoxShape shape;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final base = scheme.surfaceContainerHighest;
    final highlight = Color.alphaBlend(
      scheme.surface.withValues(alpha: 0.65),
      base,
    );
    final animation = _SkeletonScope.maybeOf(context);
    if (animation == null) {
      return Container(
        width: width,
        height: height,
        decoration: BoxDecoration(
          color: base,
          borderRadius:
              shape == BoxShape.circle ? null : BorderRadius.circular(radius),
          shape: shape,
        ),
      );
    }
    return AnimatedBuilder(
      animation: animation,
      builder: (context, child) {
        final t = animation.value;
        return Container(
          width: width,
          height: height,
          decoration: BoxDecoration(
            borderRadius:
                shape == BoxShape.circle ? null : BorderRadius.circular(radius),
            shape: shape,
            gradient: LinearGradient(
              begin: Alignment(-1.6 + 3.2 * t, 0),
              end: Alignment(-0.6 + 3.2 * t, 0),
              colors: [base, highlight, base],
              stops: const [0.25, 0.5, 0.75],
            ),
          ),
        );
      },
    );
  }
}

/// Fixed-width text line placeholder.
class AppSkeletonLine extends StatelessWidget {
  const AppSkeletonLine({
    super.key,
    this.widthFactor = 1,
    this.height = 12,
  });

  final double widthFactor;
  final double height;

  @override
  Widget build(BuildContext context) {
    return FractionallySizedBox(
      widthFactor: widthFactor.clamp(0.0, 1.0),
      alignment: Alignment.centerLeft,
      child: AppSkeletonBox(height: height),
    );
  }
}

/// Conversation-row shaped skeleton list (avatar + two lines + badge).
class AppSkeletonList extends StatelessWidget {
  const AppSkeletonList({
    super.key,
    this.itemCount = 6,
    this.padding = const EdgeInsets.symmetric(vertical: AppSpacing.xs),
  });

  final int itemCount;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    return AppSkeleton(
      child: ListView.builder(
        physics: const NeverScrollableScrollPhysics(),
        padding: padding,
        itemCount: itemCount,
        itemBuilder: (context, index) => Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.md,
            vertical: AppSpacing.sm,
          ),
          child: Row(
            children: [
              const AppSkeletonBox(
                width: 48,
                height: 48,
                shape: BoxShape.circle,
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    AppSkeletonLine(
                      widthFactor: index.isEven ? 0.42 : 0.56,
                      height: 14,
                    ),
                    const SizedBox(height: AppSpacing.xs),
                    AppSkeletonLine(
                      widthFactor: index.isEven ? 0.78 : 0.64,
                      height: 11,
                    ),
                  ],
                ),
              ),
              const SizedBox(width: AppSpacing.md),
              const AppSkeletonBox(
                width: 20,
                height: 20,
                shape: BoxShape.circle,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
