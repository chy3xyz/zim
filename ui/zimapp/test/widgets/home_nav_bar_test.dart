import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:persistent_bottom_nav_bar_v2/persistent_bottom_nav_bar_v2.dart';
import 'package:zim_common/zim_common.dart';
import 'package:zimapp/widgets/app_tab_icon.dart';

const _labelStyle = TextStyle(fontSize: 10, fontWeight: FontWeight.w600);

/// Mirrors the HomePage tab bar: same Style1 bar, same [AppTabIcon] artwork
/// and label style, so a regression in the icon sizing shows up as the
/// "BOTTOM OVERFLOWED" render error.
Widget _harness({TextScaler textScaler = TextScaler.noScaling}) {
  return MaterialApp(
    home: MediaQuery(
      data: MediaQueryData(textScaler: textScaler),
      child: Scaffold(
        body: const SizedBox.expand(),
        bottomNavigationBar: Style1BottomNavBar(
          navBarConfig: NavBarConfig(
            selectedIndex: 0,
            items: [
              ItemConfig(
                icon: const AppTabIcon(
                  asset: ImageRes.homeTab1Sel,
                  badgeCount: 2,
                ),
                inactiveIcon: const AppTabIcon(asset: ImageRes.homeTab1Nor),
                title: 'ZIM',
                textStyle: _labelStyle,
              ),
              ItemConfig(
                icon: const AppTabIcon(asset: ImageRes.homeTab2Sel),
                inactiveIcon: const AppTabIcon(asset: ImageRes.homeTab2Nor),
                title: 'Contacts',
                textStyle: _labelStyle,
              ),
              ItemConfig(
                icon: const AppTabIcon(asset: ImageRes.homeTab4Sel),
                inactiveIcon: const AppTabIcon(asset: ImageRes.homeTab4Nor),
                title: 'Mine',
                textStyle: _labelStyle,
              ),
            ],
            onItemSelected: (_) {},
          ),
        ),
      ),
    ),
  );
}

/// Decodes the tab artwork so the test exercises the real 84px intrinsic
/// image instead of an unloaded (zero-sized) placeholder.
Future<void> _loadTabArt(WidgetTester tester) async {
  await tester.runAsync(() async {
    final context = tester.element(find.byType(Scaffold));
    for (final asset in [
      ImageRes.homeTab1Sel,
      ImageRes.homeTab2Sel,
      ImageRes.homeTab4Sel,
    ]) {
      await precacheImage(AssetImage(asset, package: 'zim_common'), context);
    }
  });
  await tester.pumpAndSettle();
}

void main() {
  group('home bottom navigation', () {
    // logicalSize = physicalSize / devicePixelRatio.
    const viewports = <String, (Size, double)>{
      '1080x2400 @2.625 (emulator)': (Size(1080, 2400), 2.625),
      '1080x1920 @3 (360x640)': (Size(1080, 1920), 3),
      '1440x3040 @3.5 (411x869)': (Size(1440, 3040), 3.5),
      '828x1792 @2 (414x896)': (Size(828, 1792), 2),
    };

    for (final entry in viewports.entries) {
      testWidgets('fits without overflow at ${entry.key}', (tester) async {
        tester.view.physicalSize = entry.value.$1;
        tester.view.devicePixelRatio = entry.value.$2;
        addTearDown(tester.view.reset);

        await tester.pumpWidget(_harness());
        await _loadTabArt(tester);

        expect(tester.takeException(), isNull);
        expect(
          tester.getSize(find.byType(AppTabIcon).first),
          const Size(28, 28),
        );
        final barHeight =
            tester.getSize(find.byType(Style1BottomNavBar)).height;
        expect(barHeight, greaterThanOrEqualTo(52));
        expect(barHeight, lessThan(80));
      });
    }

    testWidgets('grows instead of overflowing with large text', (tester) async {
      tester.view.physicalSize = const Size(1080, 2400);
      tester.view.devicePixelRatio = 2.625;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        _harness(textScaler: const TextScaler.linear(1.6)),
      );
      await _loadTabArt(tester);

      expect(tester.takeException(), isNull);
    });
  });
}
