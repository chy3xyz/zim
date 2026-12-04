import 'package:flutter/material.dart';

import '../theme/app_motion.dart';
import '../theme/app_tokens.dart';

/// Animated unread counter. Pops when the count changes and hides itself at
/// zero. Uses [AnimatedSwitcher] (not [AnimatedSize]) so rapid count updates
/// from realtime events can never re-dirty a render object during layout.
class AppBadge extends StatelessWidget {
  const AppBadge({
    super.key,
    required this.count,
    this.maxCount = 99,
    this.size = 18,
    this.dot = false,
    this.color,
    this.semanticLabel,
    this.margin,
  });

  final int count;
  final int maxCount;
  final double size;
  final bool dot;
  final Color? color;
  final String? semanticLabel;
  final EdgeInsetsGeometry? margin;

  @override
  Widget build(BuildContext context) {
    final visible = count > 0;
    final label =
        semanticLabel ?? (visible ? '$count unread' : 'no unread messages');
    final bg = color ?? AppColors.unread;

    return Semantics(
      label: label,
      excludeSemantics: true,
      child: AnimatedSwitcher(
        duration: AppMotion.duration(context, AppDurations.fast),
        switchInCurve: AppCurves.emphasized,
        switchOutCurve: AppCurves.exit,
        transitionBuilder: (child, animation) {
          if (!AppMotion.enabled(context)) return child;
          return FadeTransition(
            opacity: animation,
            child: ScaleTransition(
              scale: Tween<double>(begin: 0.7, end: 1).animate(animation),
              child: child,
            ),
          );
        },
        child: visible
            ? Container(
                key: ValueKey('unread-$count'),
                margin: margin,
                constraints: BoxConstraints(minWidth: size, minHeight: size),
                padding: dot
                    ? EdgeInsets.zero
                    : const EdgeInsets.symmetric(horizontal: 5),
                decoration: BoxDecoration(
                  color: bg,
                  borderRadius: BorderRadius.circular(AppRadii.pill),
                  border: Border.all(
                    color: Theme.of(context).colorScheme.surface,
                    width: 1.5,
                  ),
                  boxShadow: [
                    BoxShadow(
                      color: bg.withValues(alpha: 0.28),
                      blurRadius: 8,
                      offset: const Offset(0, 2),
                    ),
                  ],
                ),
                alignment: Alignment.center,
                child: dot
                    ? SizedBox(width: size, height: size)
                    : Text(
                        count > maxCount ? '$maxCount+' : '$count',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: size * 0.58,
                          height: 1.15,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
              )
            : const SizedBox.shrink(key: ValueKey('unread-empty')),
      ),
    );
  }
}
