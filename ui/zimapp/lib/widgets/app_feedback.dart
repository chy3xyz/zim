import 'package:flutter/material.dart';

import '../theme/app_motion.dart';
import '../theme/app_tokens.dart';

enum AppFeedbackKind { success, info, warning, error }

/// Consistent floating snackbar with a leading semantic icon.
class AppFeedback {
  AppFeedback._();

  static void show(
    BuildContext context,
    String message, {
    AppFeedbackKind kind = AppFeedbackKind.info,
    String? actionLabel,
    VoidCallback? onAction,
    Duration duration = const Duration(seconds: 3),
  }) {
    if (message.trim().isEmpty) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (messenger == null) return;

    final (icon, color) = switch (kind) {
      AppFeedbackKind.success => (
          Icons.check_circle_rounded,
          AppColors.success
        ),
      AppFeedbackKind.info => (Icons.info_rounded, AppColors.brandSoft),
      AppFeedbackKind.warning => (Icons.error_rounded, AppColors.warning),
      AppFeedbackKind.error => (Icons.cancel_rounded, AppColors.danger),
    };

    if (kind == AppFeedbackKind.error) {
      AppMotion.haptic(HapticFeedbackType.medium);
    }

    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          duration: duration,
          content: Row(
            children: [
              Icon(icon, color: color, size: 20),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: Text(
                  message,
                  style: AppTypography.bodySmall.copyWith(color: Colors.white),
                ),
              ),
            ],
          ),
          action: actionLabel == null
              ? null
              : SnackBarAction(
                  label: actionLabel, onPressed: onAction ?? () {}),
        ),
      );
  }
}

/// Confirmation dialog built on Material 3 tokens. Returns `true` when the
/// primary action is chosen.
class AppConfirmDialog extends StatelessWidget {
  const AppConfirmDialog({
    super.key,
    required this.title,
    this.message,
    this.confirmLabel = 'Confirm',
    this.cancelLabel = 'Cancel',
    this.destructive = false,
    this.icon,
  });

  final String title;
  final String? message;
  final String confirmLabel;
  final String cancelLabel;
  final bool destructive;
  final IconData? icon;

  static Future<bool> show(
    BuildContext context, {
    required String title,
    String? message,
    String confirmLabel = 'Confirm',
    String cancelLabel = 'Cancel',
    bool destructive = false,
    IconData? icon,
  }) async {
    final result = await showDialog<bool>(
      context: context,
      builder: (_) => AppConfirmDialog(
        title: title,
        message: message,
        confirmLabel: confirmLabel,
        cancelLabel: cancelLabel,
        destructive: destructive,
        icon: icon,
      ),
    );
    return result ?? false;
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final accent = destructive ? AppColors.danger : scheme.primary;
    return AlertDialog(
      icon: icon == null
          ? null
          : Container(
              width: 52,
              height: 52,
              decoration: BoxDecoration(
                color: accent.withValues(alpha: 0.12),
                shape: BoxShape.circle,
              ),
              child: Icon(icon, color: accent, size: 26),
            ),
      title: Text(title, textAlign: TextAlign.center),
      content:
          message == null ? null : Text(message!, textAlign: TextAlign.center),
      actionsPadding: const EdgeInsets.fromLTRB(
        AppSpacing.md,
        0,
        AppSpacing.md,
        AppSpacing.md,
      ),
      actionsAlignment: MainAxisAlignment.center,
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: Text(cancelLabel),
        ),
        FilledButton(
          style: destructive
              ? FilledButton.styleFrom(backgroundColor: AppColors.dangerStrong)
              : null,
          onPressed: () {
            if (destructive) AppMotion.haptic(HapticFeedbackType.medium);
            Navigator.of(context).pop(true);
          },
          child: Text(confirmLabel),
        ),
      ],
    );
  }
}
