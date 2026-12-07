import 'package:flutter/material.dart';
import 'package:zim_common/zim_common.dart';

import 'app_badge.dart';

/// Bottom-navigation tab icon with an optional unread badge.
///
/// Tab artwork ships as full-size (84px) assets. [Image.asset] without an
/// explicit size resolves to those intrinsic logical pixels, which overflows
/// the navigation bar because `Style1BottomNavBar` sizes its item column to
/// the icon. Always render tab art through this widget so the bar stays
/// content-sized on every screen size.
class AppTabIcon extends StatelessWidget {
  const AppTabIcon({
    super.key,
    required this.asset,
    this.size = 28,
    this.badgeCount = 0,
    this.badgeSize = 16,
  });

  /// Asset path, e.g. `ImageRes.homeTab1Sel`.
  final String asset;

  /// Explicit icon box; decouples the bar height from the asset dimensions.
  final double size;

  /// Unread count shown as a badge when greater than zero.
  final int badgeCount;

  /// Diameter of the unread badge.
  final double badgeSize;

  @override
  Widget build(BuildContext context) {
    final icon = asset.toImage
      ..width = size
      ..height = size
      ..fit = BoxFit.contain;
    return SizedBox(
      width: size,
      height: size,
      child: Stack(
        alignment: Alignment.center,
        // The unread badge intentionally overhangs the icon corner.
        clipBehavior: Clip.none,
        children: [
          icon,
          Positioned(
            top: 0,
            right: 0,
            child: Transform.translate(
              offset: const Offset(3, -3),
              child: AppBadge(
                count: badgeCount,
                size: badgeSize,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
