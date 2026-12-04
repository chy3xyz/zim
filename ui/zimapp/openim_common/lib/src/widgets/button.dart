import 'package:flutter/material.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:openim_common/openim_common.dart';

class Button extends StatefulWidget {
  const Button({
    super.key,
    required this.text,
    this.enabled = true,
    this.enabledColor,
    this.disabledColor,
    this.radius,
    this.textStyle,
    this.disabledTextStyle,
    this.onTap,
    this.height,
    this.margin,
    this.padding,
    this.loading = false,
  });
  final Color? enabledColor;
  final Color? disabledColor;
  final double? radius;
  final TextStyle? textStyle;
  final TextStyle? disabledTextStyle;
  final String text;
  final double? height;
  final Function()? onTap;
  final EdgeInsetsGeometry? margin;
  final EdgeInsetsGeometry? padding;
  final bool enabled;
  final bool loading;

  @override
  State<Button> createState() => _ButtonState();
}

class _ButtonState extends State<Button> {
  bool _pressed = false;

  bool get _enabled => widget.enabled && !widget.loading;

  @override
  Widget build(BuildContext context) {
    final radius = BorderRadius.circular(widget.radius ?? 12.r);
    final enabled = _enabled;
    final gradient = widget.enabledColor == null
        ? const LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [Color(0xFF0A6FD8), Color(0xFF0050A0)],
          )
        : null;
    return Container(
      margin: widget.margin,
      child: AnimatedScale(
        scale: _pressed && enabled ? 0.985 : 1,
        duration: const Duration(milliseconds: 120),
        curve: Curves.easeOut,
        child: Material(
          type: MaterialType.transparency,
          child: Ink(
            height: widget.height ?? 48.h,
            decoration: BoxDecoration(
              color: enabled
                  ? (widget.enabledColor ??
                      (gradient == null ? Styles.c_0089FF : null))
                  : (widget.disabledColor ?? const Color(0xFFB7C4D6)),
              gradient: enabled ? gradient : null,
              borderRadius: radius,
              boxShadow: enabled && widget.enabledColor == null
                  ? [
                      BoxShadow(
                        color: Styles.c_0089FF.withValues(alpha: 0.26),
                        blurRadius: 18,
                        offset: const Offset(0, 8),
                      ),
                    ]
                  : null,
            ),
            child: InkWell(
              onTap: enabled ? widget.onTap : null,
              borderRadius: radius,
              onHighlightChanged: (value) {
                if (mounted) setState(() => _pressed = value);
              },
              splashColor: Colors.white24,
              highlightColor: Colors.white10,
              child: Container(
                alignment: Alignment.center,
                padding: widget.padding,
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (widget.loading) ...[
                      SizedBox(
                        width: 18.w,
                        height: 18.w,
                        child: const CircularProgressIndicator(
                          strokeWidth: 2,
                          valueColor:
                              AlwaysStoppedAnimation<Color>(Colors.white),
                        ),
                      ),
                      8.horizontalSpace,
                    ],
                    Flexible(
                      child: Text(
                        widget.text,
                        style: enabled
                            ? widget.textStyle ?? Styles.ts_FFFFFF_17sp_semibold
                            : (widget.disabledTextStyle ??
                                widget.textStyle ??
                                Styles.ts_FFFFFF_17sp_semibold),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class ImageTextButton extends StatelessWidget {
  const ImageTextButton({
    super.key,
    required this.icon,
    required this.text,
    this.textStyle,
    this.color,
    this.height,
    this.onTap,
  });
  final String icon;
  final String text;
  final TextStyle? textStyle;
  final Color? color;
  final double? height;
  final Function()? onTap;

  ImageTextButton.call({super.key, this.onTap})
      : icon = ImageRes.audioAndVideoCall,
        text = StrRes.audioAndVideoCall,
        color = Styles.c_FFFFFF,
        textStyle = null,
        height = null;

  ImageTextButton.message({super.key, this.onTap})
      : icon = ImageRes.message,
        text = StrRes.sendMessage,
        color = Styles.c_0089FF,
        textStyle = Styles.ts_FFFFFF_17sp,
        height = null;

  @override
  Widget build(BuildContext context) {
    return Material(
      child: Ink(
        height: height ?? 46.h,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(6.r),
          color: color,
        ),
        child: InkWell(
          onTap: onTap,
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              icon.toImage
                ..width = 20.w
                ..height = 20.h,
              6.horizontalSpace,
              text.toText..style = textStyle ?? Styles.ts_0C1C33_17sp,
            ],
          ),
        ),
      ),
    );
  }
}
