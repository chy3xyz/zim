import 'package:flutter/material.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:openim_common/openim_common.dart';

enum BubbleType {
  send,
  receiver,
}

class ChatBubble extends StatelessWidget {
  const ChatBubble({
    super.key,
    this.margin,
    this.constraints,
    this.alignment = Alignment.center,
    this.backgroundColor,
    this.child,
    required this.bubbleType,
  });
  final EdgeInsetsGeometry? margin;
  final BoxConstraints? constraints;
  final AlignmentGeometry? alignment;
  final Color? backgroundColor;
  final Widget? child;
  final BubbleType bubbleType;

  bool get isISend => bubbleType == BubbleType.send;

  /// Deep enough for white 15-17sp text to meet WCAG AA on every gradient stop.
  static const LinearGradient _sendGradient = LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: [Color(0xFF0A6FD8), Color(0xFF0050A0)],
  );

  @override
  Widget build(BuildContext context) => Container(
        constraints: constraints,
        margin: margin,
        padding: EdgeInsets.symmetric(horizontal: 14.w, vertical: 10.h),
        alignment: alignment,
        decoration: BoxDecoration(
          color: backgroundColor ?? (isISend ? null : Styles.c_FFFFFF),
          gradient: backgroundColor == null && isISend ? _sendGradient : null,
          borderRadius: borderRadius(isISend),
          border: isISend
              ? null
              : Border.all(
                  color: Styles.c_E8EAEF.withValues(alpha: 0.7),
                  width: 0.6,
                ),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.045),
              blurRadius: 10,
              offset: const Offset(0, 3),
            ),
          ],
        ),
        child: child,
      );
}
