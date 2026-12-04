import 'package:flutter/material.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:get/get.dart';
import 'package:openim_common/openim_common.dart';

import '../theme/app_motion.dart';
import '../theme/app_tokens.dart';
import 'app_backdrop.dart';

/// Shared scaffold for the registration / password-reset flows.
///
/// Keeps the original single-scroll content contract but adds the brand
/// backdrop and a 44px back affordance.
class RegisterBgView extends StatelessWidget {
  const RegisterBgView({
    super.key,
    required this.child,
  });
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return AppBrandBackdrop(
      child: Material(
        color: Colors.transparent,
        child: TouchCloseSoftKeyboard(
          child: SingleChildScrollView(
            padding: EdgeInsets.only(bottom: 24.h),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SafeArea(
                  bottom: false,
                  child: Padding(
                    padding: EdgeInsets.only(
                      left: 16.w,
                      top: 8.h,
                    ),
                    child: Material(
                      color: scheme.surface.withValues(alpha: 0.72),
                      shape: const CircleBorder(),
                      child: InkWell(
                        customBorder: const CircleBorder(),
                        onTap: () {
                          AppMotion.haptic(HapticFeedbackType.selection);
                          Get.back();
                        },
                        child: SizedBox(
                          width: kMinTapTarget,
                          height: kMinTapTarget,
                          child: Icon(
                            Icons.arrow_back_ios_new_rounded,
                            size: 18,
                            color: scheme.onSurface,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                28.verticalSpace,
                Padding(
                  padding: EdgeInsets.symmetric(horizontal: 24.w),
                  child: child,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
