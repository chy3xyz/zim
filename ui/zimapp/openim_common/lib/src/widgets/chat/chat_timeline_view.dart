import 'package:flutter/material.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:openim_common/openim_common.dart';

class ChatTimelineView extends StatelessWidget {
  const ChatTimelineView({
    super.key,
    required this.timeStr,
    this.margin,
  });
  final String timeStr;
  final EdgeInsetsGeometry? margin;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      margin: margin,
      padding: EdgeInsets.symmetric(vertical: 3.h, horizontal: 10.w),
      decoration: BoxDecoration(
        color: Styles.c_FFFFFF.withValues(alpha: 0.72),
        borderRadius: BorderRadius.circular(999.r),
        border: Border.all(
          color: Styles.c_E8EAEF.withValues(alpha: 0.7),
          width: 0.5,
        ),
      ),
      child: timeStr.toText
        ..style = Styles.ts_8E9AB0_12sp.copyWith(
          color: isDark ? const Color(0xFFC3CBD8) : const Color(0xFF4A5A73),
          fontSize: 11.sp,
          fontWeight: FontWeight.w500,
        ),
    );
  }
}
