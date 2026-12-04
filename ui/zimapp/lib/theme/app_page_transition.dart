import 'package:flutter/material.dart';
import 'package:get/get.dart';

/// Global GetX route transition: short fade + subtle slide.
///
/// GetX routes (`Get.to`) do not consult `ThemeData.pageTransitionsTheme`;
/// they use `Get.customTransition` instead. Setting this on `GetMaterialApp`
/// keeps navigation consistent while GetX still wraps the child in its
/// Cupertino back-gesture detector (iOS swipe-back keeps working).
class AppPageTransition extends CustomTransition {
  AppPageTransition();

  @override
  Widget buildTransition(
    BuildContext context,
    Curve? curve,
    Alignment? alignment,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    if (MediaQuery.maybeDisableAnimationsOf(context) ?? false) {
      return child;
    }
    // GetX already applies the route curve before invoking the custom
    // transition, so [animation] is used as-is.
    return FadeTransition(
      opacity: animation,
      child: SlideTransition(
        position: Tween<Offset>(
          begin: const Offset(0.04, 0.012),
          end: Offset.zero,
        ).animate(animation),
        child: child,
      ),
    );
  }
}
