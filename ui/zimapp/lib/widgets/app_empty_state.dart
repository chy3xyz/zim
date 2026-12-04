import 'package:flutter/material.dart';

import '../theme/app_motion.dart';
import '../theme/app_tokens.dart';

/// Friendly empty state: gradient icon medallion, headline, supporting copy
/// and an optional action. Used by lists, search and error-ish placeholder
/// states (icon/color can be overridden for errors).
class AppEmptyState extends StatelessWidget {
  const AppEmptyState({
    super.key,
    required this.title,
    this.message,
    this.icon = Icons.inbox_rounded,
    this.action,
    this.compact = false,
    this.gradient,
  });

  final String title;
  final String? message;
  final IconData icon;
  final Widget? action;
  final bool compact;
  final Gradient? gradient;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final medallion = compact ? 64.0 : 88.0;
    return Center(
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: AppSpacing.xl,
          vertical: compact ? AppSpacing.lg : AppSpacing.xxl,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: medallion,
              height: medallion,
              decoration: BoxDecoration(
                gradient: gradient ?? AppGradients.surfaceGlow,
                color: gradient == null ? scheme.surfaceContainerHighest : null,
                shape: BoxShape.circle,
              ),
              child: Icon(
                icon,
                size: medallion * 0.42,
                color: scheme.primary,
              ),
            ),
            SizedBox(height: compact ? AppSpacing.sm : AppSpacing.md),
            Text(
              title,
              textAlign: TextAlign.center,
              style: AppTypography.subtitle.copyWith(color: scheme.onSurface),
            ),
            if (message != null && message!.isNotEmpty) ...[
              const SizedBox(height: AppSpacing.xs),
              Text(
                message!,
                textAlign: TextAlign.center,
                style: AppTypography.bodySmall
                    .copyWith(color: scheme.onSurfaceVariant),
              ),
            ],
            if (action != null) ...[
              const SizedBox(height: AppSpacing.md),
              action!,
            ],
          ],
        ),
      ),
    );
  }
}

/// Error variant with the same layout language.
class AppErrorState extends StatelessWidget {
  const AppErrorState({
    super.key,
    required this.title,
    this.message,
    this.onRetry,
    this.retryLabel = 'Retry',
  });

  final String title;
  final String? message;
  final VoidCallback? onRetry;
  final String retryLabel;

  @override
  Widget build(BuildContext context) {
    return AppEmptyState(
      icon: Icons.cloud_off_rounded,
      title: title,
      message: message,
      gradient: LinearGradient(
        colors: [
          AppColors.danger.withValues(alpha: 0.14),
          AppColors.danger.withValues(alpha: 0.02),
        ],
      ),
      action: onRetry == null
          ? null
          : TextButton.icon(
              onPressed: () {
                AppMotion.haptic();
                onRetry!.call();
              },
              icon: const Icon(Icons.refresh_rounded, size: 18),
              label: Text(retryLabel),
            ),
    );
  }
}
