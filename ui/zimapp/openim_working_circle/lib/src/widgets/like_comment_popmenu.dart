import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:openim_common/openim_common.dart';

class LikeCommentPopMenu extends StatefulWidget {
  const LikeCommentPopMenu({
    super.key,
    this.onPositionCallback,
    this.onTapLike,
    this.onTapComment,
    this.isLike = false,
  });
  final Function(Offset position, Size size)? onPositionCallback;
  final Function()? onTapLike;
  final Function()? onTapComment;
  final bool isLike;

  @override
  State<LikeCommentPopMenu> createState() => _PopMenuState();
}

class _PopMenuState extends State<LikeCommentPopMenu> {
  @override
  void initState() {
    WidgetsBinding.instance.addPostFrameCallback((call) {
      if (mounted) {
        RenderBox? renderBox = context.findRenderObject() as RenderBox?;
        if (null != renderBox) {
          Size size = renderBox.size;
          Offset position = renderBox.localToGlobal(Offset.zero);
          widget.onPositionCallback?.call(position, size);
        }
      }
    });
    super.initState();
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: EdgeInsets.symmetric(horizontal: 2.w),
      decoration: BoxDecoration(
        color: Styles.c_0C1C33_opacity85,
        borderRadius: BorderRadius.circular(999.r),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.18),
            offset: Offset(0, 4.h),
            blurRadius: 12.r,
            spreadRadius: 0,
          ),
        ],
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _buildItemView(
            widget.isLike ? Icons.thumb_up : Icons.thumb_up_alt_outlined,
            StrRes.like,
            onTap: widget.onTapLike,
            color: widget.isLike ? Styles.c_0089FF : Styles.c_FFFFFF,
            active: widget.isLike,
          ),
          Container(
            height: 16.h,
            width: .5.w,
            color: Colors.white.withValues(alpha: 0.22),
          ),
          _buildItemView(
            Icons.chat_bubble_outline_rounded,
            StrRes.comment,
            onTap: widget.onTapComment,
            color: Styles.c_FFFFFF,
          ),
        ],
      ),
    );
  }

  GestureDetector _buildItemView(
    IconData icon,
    String label, {
    Function()? onTap,
    Color? color,
    bool active = false,
  }) =>
      GestureDetector(
        behavior: HitTestBehavior.translucent,
        onTap: onTap == null
            ? null
            : () {
                HapticFeedback.selectionClick();
                onTap();
              },
        child: Container(
          height: 30.h,
          constraints: BoxConstraints(minWidth: 62.w),
          padding: EdgeInsets.symmetric(horizontal: 8.w),
          alignment: Alignment.center,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              AnimatedSwitcher(
                duration: const Duration(milliseconds: 180),
                transitionBuilder: (child, animation) => ScaleTransition(
                  scale: Tween<double>(begin: 0.7, end: 1).animate(animation),
                  child: FadeTransition(opacity: animation, child: child),
                ),
                child: Icon(
                  icon,
                  key: ValueKey('$icon-$active'),
                  size: 15.w,
                  color: color,
                ),
              ),
              3.horizontalSpace,
              label.toText
                ..style = Styles.ts_FFFFFF_12sp
                ..maxLines = 1,
            ],
          ),
        ),
      );
}
