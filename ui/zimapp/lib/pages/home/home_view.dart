import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:zim_common/zim_common.dart';
import 'package:persistent_bottom_nav_bar_v2/persistent_bottom_nav_bar_v2.dart';

import '../../core/controller/theme_controller.dart';
import '../../widgets/app_tab_icon.dart';
import '../contacts/contacts_view.dart';
import '../conversation/conversation_view.dart';
import '../mine/mine_view.dart';
import 'home_logic.dart';

class HomePage extends StatelessWidget {
  final logic = Get.find<HomeLogic>();
  final themeController = Get.find<ThemeController>();
  HomePage({super.key});

  List<PersistentTabConfig> _tabs() => [
        PersistentTabConfig(
          screen: ConversationPage(),
          item: ItemConfig(
            icon: GestureDetector(
              onDoubleTap: () {
                logic.scrollToUnreadMessage();
              },
              child: AppTabIcon(
                asset: ImageRes.homeTab1Sel,
                badgeCount: logic.unreadMsgCount.value,
              ),
            ),
            inactiveIcon: AppTabIcon(
              asset: ImageRes.homeTab1Nor,
              badgeCount: logic.unreadMsgCount.value,
            ),
            title: StrRes.home,
            textStyle: Styles.ts_0089FF_10sp_semibold,
          ),
        ),
        PersistentTabConfig(
          screen: ContactsPage(),
          item: ItemConfig(
            icon: AppTabIcon(
              asset: ImageRes.homeTab2Sel,
              badgeCount: logic.unhandledCount.value,
            ),
            inactiveIcon: AppTabIcon(
              asset: ImageRes.homeTab2Nor,
              badgeCount: logic.unhandledCount.value,
            ),
            title: StrRes.contacts,
            textStyle: Styles.ts_0089FF_10sp_semibold,
          ),
        ),
        PersistentTabConfig(
          screen: MinePage(),
          item: ItemConfig(
            icon: AppTabIcon(asset: ImageRes.homeTab4Sel),
            inactiveIcon: AppTabIcon(asset: ImageRes.homeTab4Nor),
            title: StrRes.mine,
            textStyle: Styles.ts_0089FF_10sp_semibold,
          ),
        ),
      ];

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Obx(
      () {
        themeController.themeMode;

        return Scaffold(
          backgroundColor: scheme.surface,
          body: PersistentTabView(
            tabs: _tabs(),
            navBarBuilder: (navBarConfig) => Style1BottomNavBar(
              navBarConfig: navBarConfig,
              // No fixed height: the bar hugs icon + label + decoration
              // padding, so it can never overflow (and grows with text scale).
              navBarDecoration: NavBarDecoration(
                color: scheme.surface,
                border: Border(
                  top: BorderSide(
                    color: scheme.outline.withValues(alpha: 0.55),
                    width: 0.5,
                  ),
                ),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.04),
                    blurRadius: 18,
                    offset: const Offset(0, -6),
                  ),
                ],
              ),
            ),
            navBarOverlap: const NavBarOverlap.none(),
            screenTransitionAnimation: const ScreenTransitionAnimation.none(),
          ),
        );
      },
    );
  }
}
