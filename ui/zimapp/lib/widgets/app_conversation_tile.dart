import 'package:flutter/material.dart';

import '../theme/app_motion.dart';
import '../theme/app_tokens.dart';
import 'app_avatar.dart';
import 'app_badge.dart';
import 'app_typing_indicator.dart';

/// Presentational conversation row (no GetX dependency) shared by the
/// conversation list and widget tests. Handles unread emphasis, muted state,
/// pinned ribbon, typing preview and staggered entrance.
class AppConversationTile extends StatelessWidget {
  const AppConversationTile({
    super.key,
    required this.title,
    this.preview,
    this.previewPrefix,
    this.previewStyle,
    this.previewWidget,
    this.time,
    this.avatarUrl,
    this.avatarName,
    this.isGroup = false,
    this.unreadCount = 0,
    this.muted = false,
    this.pinned = false,
    this.typing = false,
    this.showOnline = false,
    this.online = false,
    this.statusIcon,
    this.trailing,
    this.onTap,
    this.onLongPress,
    this.entranceIndex = -1,
    this.heroTag,
    this.semanticsLabel,
  });

  final String title;
  final String? preview;
  final String? previewPrefix;
  final TextStyle? previewStyle;
  final Widget? previewWidget;
  final String? time;
  final String? avatarUrl;
  final String? avatarName;
  final bool isGroup;
  final int unreadCount;
  final bool muted;
  final bool pinned;
  final bool typing;
  final bool showOnline;
  final bool online;
  final Widget? statusIcon;
  final Widget? trailing;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final int entranceIndex;
  final Object? heroTag;
  final String? semanticsLabel;

  bool get _hasUnread => unreadCount > 0;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final accentText = scheme.brightness == Brightness.dark
        ? AppColors.brandSoft
        : AppColors.brandStrong;
    final titleColor =
        muted && !_hasUnread ? scheme.onSurfaceVariant : scheme.onSurface;
    final previewColor = scheme.onSurfaceVariant;

    final tile = RepaintBoundary(
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onTap == null
              ? null
              : () {
                  AppMotion.haptic(HapticFeedbackType.selection);
                  onTap!.call();
                },
          onLongPress: onLongPress,
          child: Stack(
            children: [
              if (pinned)
                const Positioned(
                  left: 0,
                  top: 12,
                  bottom: 12,
                  child: _PinnedBar(),
                ),
              ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 72),
                child: Padding(
                  padding: EdgeInsets.fromLTRB(
                    AppSpacing.md + (pinned ? 4 : 0),
                    AppSpacing.sm,
                    AppSpacing.md,
                    AppSpacing.sm,
                  ),
                  child: Row(
                    children: [
                      AppAvatar(
                        size: 50,
                        imageUrl: avatarUrl,
                        name: avatarName ?? title,
                        isGroup: isGroup,
                        heroTag: heroTag,
                        presence: showOnline
                            ? (online
                                ? AppPresence.online
                                : AppPresence.offline)
                            : null,
                      ),
                      const SizedBox(width: AppSpacing.sm),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Row(
                              children: [
                                Flexible(
                                  child: Text(
                                    title,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: AppTypography.body.copyWith(
                                      color: titleColor,
                                      fontSize: 16,
                                      fontWeight: _hasUnread
                                          ? FontWeight.w700
                                          : FontWeight.w600,
                                    ),
                                  ),
                                ),
                                if (pinned) ...[
                                  const SizedBox(width: 6),
                                  Icon(
                                    Icons.push_pin_rounded,
                                    size: 13,
                                    color: accentText.withValues(alpha: 0.85),
                                  ),
                                ],
                                const Spacer(),
                                if (time != null)
                                  Padding(
                                    padding: const EdgeInsets.only(left: 6),
                                    child: Text(
                                      time!,
                                      maxLines: 1,
                                      style: AppTypography.caption.copyWith(
                                        color: _hasUnread
                                            ? accentText
                                            : previewColor.withValues(
                                                alpha: 0.9),
                                        fontWeight: _hasUnread
                                            ? FontWeight.w600
                                            : FontWeight.w400,
                                        fontSize: 11.5,
                                      ),
                                    ),
                                  ),
                                if (muted)
                                  Padding(
                                    padding: const EdgeInsets.only(left: 4),
                                    child: Icon(
                                      Icons.notifications_off_rounded,
                                      size: 13,
                                      color:
                                          previewColor.withValues(alpha: 0.75),
                                    ),
                                  ),
                              ],
                            ),
                            const SizedBox(height: 4),
                            Row(
                              children: [
                                if (statusIcon != null) ...[
                                  statusIcon!,
                                  const SizedBox(width: 4),
                                ],
                                if (typing)
                                  const AppTypingIndicator()
                                else if (previewWidget != null)
                                  Expanded(child: previewWidget!)
                                else
                                  Expanded(
                                    child: RichText(
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      text: TextSpan(
                                        text: previewPrefix ?? '',
                                        style: AppTypography.bodySmall.copyWith(
                                          color: accentText,
                                          fontWeight: FontWeight.w600,
                                        ),
                                        children: [
                                          TextSpan(
                                            text: preview ?? '',
                                            style: previewStyle ??
                                                AppTypography.bodySmall
                                                    .copyWith(
                                                  color: previewColor,
                                                ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                if (trailing != null) ...[
                                  const SizedBox(width: 6),
                                  trailing!,
                                ],
                                if (_hasUnread) ...[
                                  const SizedBox(width: 8),
                                  AppBadge(
                                    count: unreadCount,
                                    color: muted
                                        ? AppColors.lightTextTertiary
                                        : AppColors.unread,
                                  ),
                                ],
                              ],
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );

    final labelled = Semantics(
      button: onTap != null,
      label: semanticsLabel ??
          [
            title,
            if (preview != null && preview!.isNotEmpty) preview!,
            if (_hasUnread) '$unreadCount unread',
            if (pinned) 'pinned',
            if (muted) 'muted',
            if (time != null) time!,
          ].join(', '),
      excludeSemantics: true,
      child: tile,
    );

    if (entranceIndex >= 0) {
      return AppFadeSlide(index: entranceIndex, child: labelled);
    }
    return labelled;
  }
}

class _PinnedBar extends StatelessWidget {
  const _PinnedBar();

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 3,
      decoration: BoxDecoration(
        gradient: AppGradients.brand,
        borderRadius: BorderRadius.circular(AppRadii.pill),
      ),
    );
  }
}
