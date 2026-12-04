import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:openim_common/openim_common.dart';

/// Voice message body: duration + a tiny waveform that animates while playing.
class ChatVoiceView extends StatelessWidget {
  final bool isISend;
  final String? soundPath;
  final String? soundUrl;
  final int? duration;
  final bool isPlaying;

  const ChatVoiceView({
    super.key,
    required this.isISend,
    this.soundPath,
    this.soundUrl,
    this.duration,
    this.isPlaying = false,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final color = isISend
        ? Styles.c_FFFFFF
        : (isDark ? const Color(0xFF8FC7FF) : const Color(0xFF0068E6));
    final durationText = '${duration ?? 0}``';
    final width = 26.0 + (duration ?? 0).clamp(0, 60) / 60 * 46;

    final durationLabel = Text(
      durationText,
      style: TextStyle(
        color: color,
        fontSize: 14.sp,
        fontWeight: FontWeight.w500,
      ),
    );
    final icon = Icon(
      isPlaying ? Icons.volume_up_rounded : Icons.graphic_eq_rounded,
      size: 18.sp,
      color: color,
    );
    final wave = SizedBox(
      width: width,
      height: 20.h,
      child: _VoiceWave(
        color: color,
        isPlaying: isPlaying,
      ),
    );

    return Container(
      margin: EdgeInsets.only(
        left: isISend ? _margin : 0,
        right: !isISend ? _margin : 0,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: isISend
            ? [
                durationLabel,
                6.horizontalSpace,
                wave,
                6.horizontalSpace,
                icon,
              ]
            : [
                icon,
                6.horizontalSpace,
                wave,
                6.horizontalSpace,
                durationLabel,
              ],
      ),
    );
  }

  double get _margin {
    // 60  100.w
    // duration x
    final maxWidth = 90.w;
    const maxDuration = 60;
    double diff = (duration ?? 0) * maxWidth / maxDuration;
    return diff > maxWidth ? maxWidth : diff;
  }
}

class _VoiceWave extends StatefulWidget {
  const _VoiceWave({required this.color, required this.isPlaying});

  final Color color;
  final bool isPlaying;

  @override
  State<_VoiceWave> createState() => _VoiceWaveState();
}

class _VoiceWaveState extends State<_VoiceWave>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1100),
  );

  @override
  void initState() {
    super.initState();
    if (widget.isPlaying) _controller.repeat();
  }

  @override
  void didUpdateWidget(covariant _VoiceWave oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.isPlaying && !_controller.isAnimating) {
      _controller.repeat();
    } else if (!widget.isPlaying && _controller.isAnimating) {
      _controller.stop();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    const bars = 11;
    return AnimatedBuilder(
      animation: _controller,
      builder: (context, child) {
        return Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          crossAxisAlignment: CrossAxisAlignment.center,
          children: List.generate(bars, (index) {
            final base = 0.32 + 0.68 * ((math.sin(index * 1.7) + 1) / 2);
            final phase = index * 0.7;
            final pulse = widget.isPlaying
                ? 0.55 +
                    0.45 * math.sin(_controller.value * math.pi * 2 + phase)
                : 0.72;
            final height = (base * pulse * 18).clamp(3.0, 18.0);
            return AnimatedContainer(
              duration: const Duration(milliseconds: 120),
              width: 2.2,
              height: height,
              decoration: BoxDecoration(
                color: widget.color
                    .withValues(alpha: widget.isPlaying ? 0.95 : 0.6),
                borderRadius: BorderRadius.circular(2),
              ),
            );
          }),
        );
      },
    );
  }
}
