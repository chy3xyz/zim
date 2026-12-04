import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'app_tokens.dart';

/// Motion helpers shared by the design system.
///
/// Every animation funnels through [enabled] / [duration] so that
/// `MediaQuery.disableAnimations` (OS "reduce motion") turns animations into
/// instant state changes without branching in every widget.
class AppMotion {
  AppMotion._();

  static bool enabled(BuildContext context) =>
      !(MediaQuery.maybeDisableAnimationsOf(context) ?? false);

  static Duration duration(BuildContext context, Duration duration) =>
      enabled(context) ? duration : Duration.zero;

  static Duration stagger(BuildContext context, int index, {int maxSteps = 8}) {
    final step = index.clamp(0, maxSteps);
    return duration(context, AppDurations.stagger * step);
  }

  /// Triggers [HapticFeedback.lightImpact] but never throws on platforms
  /// without a haptic engine (web, desktop).
  static Future<void> haptic(
      [HapticFeedbackType type = HapticFeedbackType.light]) async {
    try {
      switch (type) {
        case HapticFeedbackType.light:
          await HapticFeedback.lightImpact();
        case HapticFeedbackType.medium:
          await HapticFeedback.mediumImpact();
        case HapticFeedbackType.heavy:
          await HapticFeedback.heavyImpact();
        case HapticFeedbackType.selection:
          await HapticFeedback.selectionClick();
      }
    } catch (_) {
      // Best-effort only.
    }
  }
}

enum HapticFeedbackType { light, medium, heavy, selection }

/// Fade + slide entrance used for list rows, cards and auth content.
///
/// [index] enables a subtle stagger (capped at 8 steps) and can be reused for
/// paginated lists because the animation runs once per element mount.
class AppFadeSlide extends StatefulWidget {
  const AppFadeSlide({
    super.key,
    required this.child,
    this.index = 0,
    this.offset = const Offset(0, 0.06),
    this.duration = AppDurations.base,
    this.animate = true,
  });

  final Widget child;
  final int index;
  final Offset offset;
  final Duration duration;

  /// Set to false for reduced-motion or for rows that are rebuilt frequently.
  final bool animate;

  @override
  State<AppFadeSlide> createState() => _AppFadeSlideState();
}

class _AppFadeSlideState extends State<AppFadeSlide>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  Timer? _timer;
  bool _started = false;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(vsync: this, duration: widget.duration);
    if (!widget.animate) {
      _controller.value = 1;
      _started = true;
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    if (!AppMotion.enabled(context) || !widget.animate) {
      _controller.value = 1;
      return;
    }
    final delay = AppMotion.stagger(context, widget.index);
    if (delay == Duration.zero) {
      _controller.forward();
    } else {
      _timer = Timer(delay, () {
        if (mounted) _controller.forward();
      });
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_controller.value == 1) return widget.child;
    final curved = CurvedAnimation(
      parent: _controller,
      curve: AppCurves.emphasized,
    );
    return FadeTransition(
      opacity: curved,
      child: SlideTransition(
        position: Tween<Offset>(
          begin: widget.offset,
          end: Offset.zero,
        ).animate(curved),
        child: widget.child,
      ),
    );
  }
}

/// Press-scale feedback for buttons/cards. Tap handling is optional: when
/// [onTap] is null the child keeps its own gesture recognizers.
class AppPressScale extends StatefulWidget {
  const AppPressScale({
    super.key,
    required this.child,
    this.onTap,
    this.onLongPress,
    this.scale = 0.97,
    this.haptic = false,
    this.semanticLabel,
  });

  final Widget child;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final double scale;
  final bool haptic;
  final String? semanticLabel;

  @override
  State<AppPressScale> createState() => _AppPressScaleState();
}

class _AppPressScaleState extends State<AppPressScale> {
  bool _pressed = false;

  void _setPressed(bool value) {
    if (!mounted || _pressed == value) return;
    setState(() => _pressed = value);
  }

  void _handleTap() {
    if (widget.haptic) AppMotion.haptic();
    widget.onTap?.call();
  }

  void _handleLongPress() {
    if (widget.haptic) AppMotion.haptic(HapticFeedbackType.medium);
    widget.onLongPress?.call();
  }

  @override
  Widget build(BuildContext context) {
    final enabled = AppMotion.enabled(context);
    Widget child = AnimatedScale(
      scale: enabled && _pressed ? widget.scale : 1,
      duration: enabled ? AppDurations.fast : Duration.zero,
      curve: AppCurves.standard,
      child: widget.child,
    );

    if (widget.onTap == null && widget.onLongPress == null) {
      return child;
    }

    child = GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapDown: (_) => _setPressed(true),
      onTapUp: (_) => _setPressed(false),
      onTapCancel: () => _setPressed(false),
      onTap: widget.onTap == null ? null : _handleTap,
      onLongPress: widget.onLongPress == null ? null : _handleLongPress,
      child: child,
    );

    if (widget.semanticLabel != null) {
      child = Semantics(
        button: true,
        label: widget.semanticLabel,
        child: child,
      );
    }
    return child;
  }
}

/// AnimatedSwitcher preset (fade + slight scale) for state swaps such as
/// skeleton -> content, unread badge counts and loading indicators.
class AppAnimatedSwitcher extends StatelessWidget {
  const AppAnimatedSwitcher({
    super.key,
    required this.child,
    this.duration = AppDurations.base,
    this.alignment = Alignment.center,
  });

  final Widget child;
  final Duration duration;
  final AlignmentGeometry alignment;

  @override
  Widget build(BuildContext context) {
    final enabled = AppMotion.enabled(context);
    return AnimatedSwitcher(
      duration: enabled ? duration : Duration.zero,
      switchInCurve: AppCurves.emphasized,
      switchOutCurve: AppCurves.exit,
      layoutBuilder: (currentChild, previousChildren) => Stack(
        alignment: alignment,
        children: [
          ...previousChildren,
          if (currentChild != null) currentChild,
        ],
      ),
      transitionBuilder: (child, animation) {
        if (!enabled) return child;
        return FadeTransition(
          opacity: animation,
          child: ScaleTransition(
            scale: Tween<double>(begin: 0.92, end: 1).animate(animation),
            child: child,
          ),
        );
      },
      child: child,
    );
  }
}
