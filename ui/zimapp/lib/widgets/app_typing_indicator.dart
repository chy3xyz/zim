import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../theme/app_motion.dart';

/// Three bouncing dots used for "typing…" states. Static (but visible) when
/// animations are disabled.
class AppTypingIndicator extends StatefulWidget {
  const AppTypingIndicator({
    super.key,
    this.color,
    this.dotSize = 5,
    this.spacing = 3,
  });

  final Color? color;
  final double dotSize;
  final double spacing;

  @override
  State<AppTypingIndicator> createState() => _AppTypingIndicatorState();
}

class _AppTypingIndicatorState extends State<AppTypingIndicator>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
      vsync: this, duration: const Duration(milliseconds: 900));

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && AppMotion.enabled(context)) _controller.repeat();
    });
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final color =
        widget.color ?? Theme.of(context).colorScheme.onSurfaceVariant;
    return Semantics(
      label: 'Typing',
      child: AnimatedBuilder(
        animation: _controller,
        builder: (context, child) {
          final enabled = AppMotion.enabled(context);
          return Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (var i = 0; i < 3; i++) ...[
                if (i > 0) SizedBox(width: widget.spacing),
                Transform.translate(
                  offset: Offset(
                    0,
                    enabled
                        ? -math
                                .sin(
                                    (_controller.value * 2 * math.pi) - i * 0.8)
                                .clamp(-1.0, 1.0) *
                            2.2
                        : 0,
                  ),
                  child: Container(
                    width: widget.dotSize,
                    height: widget.dotSize,
                    decoration: BoxDecoration(
                      color: color,
                      shape: BoxShape.circle,
                    ),
                  ),
                ),
              ],
            ],
          );
        },
      ),
    );
  }
}
