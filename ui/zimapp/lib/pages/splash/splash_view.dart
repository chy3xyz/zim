import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:openim_common/openim_common.dart';

import '../../theme/app_tokens.dart';
import '../../widgets/app_backdrop.dart';
import 'splash_logic.dart';

class SplashPage extends StatelessWidget {
  final logic = Get.find<SplashLogic>();

  SplashPage({super.key});

  @override
  Widget build(BuildContext context) {
    final reduceMotion = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    final scheme = Theme.of(context).colorScheme;
    final duration =
        reduceMotion ? Duration.zero : const Duration(milliseconds: 950);

    return Scaffold(
      body: AppBrandBackdrop(
        child: Center(
          child: TweenAnimationBuilder<double>(
            tween: Tween<double>(begin: 0, end: 1),
            duration: duration,
            curve: AppCurves.emphasized,
            builder: (context, value, child) {
              return Opacity(
                opacity: value.clamp(0.0, 1.0),
                child: Transform.translate(
                  offset: Offset(0, 18 * (1 - value)),
                  child: Transform.scale(
                    scale: 0.88 + 0.12 * value,
                    child: child,
                  ),
                ),
              );
            },
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  padding: const EdgeInsets.all(6),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(AppRadii.xl + 6),
                    color: scheme.surface.withValues(alpha: 0.55),
                    border: Border.all(
                      color: scheme.surface.withValues(alpha: 0.8),
                    ),
                    boxShadow: [
                      BoxShadow(
                        color: AppColors.brand.withValues(alpha: 0.30),
                        blurRadius: 44,
                        offset: const Offset(0, 18),
                      ),
                    ],
                  ),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(AppRadii.xl),
                    child: Image.asset(
                      ImageRes.splashLogo,
                      package: 'openim_common',
                      width: 96,
                      height: 96,
                      fit: BoxFit.cover,
                      filterQuality: FilterQuality.high,
                    ),
                  ),
                ),
                const SizedBox(height: AppSpacing.lg),
                Text(
                  'ZIM',
                  style: AppTypography.display.copyWith(
                    color: scheme.onSurface,
                    letterSpacing: 8,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  'MESSENGER',
                  style: AppTypography.overline.copyWith(
                    color: scheme.onSurfaceVariant,
                    letterSpacing: 4.4,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
