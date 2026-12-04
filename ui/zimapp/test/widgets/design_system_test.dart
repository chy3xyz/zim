import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openim/theme/app_motion.dart';
import 'package:openim/theme/app_theme.dart';
import 'package:openim/theme/app_tokens.dart';
import 'package:openim/widgets/design_system.dart';

Finder _semanticsWith(String text) => find.byWidgetPredicate(
      (widget) =>
          widget is Semantics && (widget.properties.label ?? '').contains(text),
    );

Widget _wrap(
  Widget child, {
  ThemeData? theme,
  bool disableAnimations = true,
  TextScaler textScaler = TextScaler.noScaling,
}) {
  return MaterialApp(
    theme: theme ?? AppTheme.light,
    home: MediaQuery(
      data: MediaQueryData(
        disableAnimations: disableAnimations,
        textScaler: textScaler,
      ),
      child: Scaffold(body: Center(child: child)),
    ),
  );
}

void main() {
  group('AppAvatar', () {
    testWidgets('renders deterministic initial fallback', (tester) async {
      await tester.pumpWidget(_wrap(
        const AppAvatar(name: 'alice', size: 48),
      ));

      expect(find.text('A'), findsOneWidget);
      expect(_semanticsWith('alice'), findsOneWidget);
    });

    testWidgets('renders group glyph and presence dot', (tester) async {
      await tester.pumpWidget(_wrap(
        const AppAvatar(
          name: 'Team',
          isGroup: true,
          presence: AppPresence.online,
        ),
      ));

      expect(find.byIcon(Icons.groups_rounded), findsOneWidget);
      expect(_semanticsWith('Online'), findsOneWidget);
      expect(_semanticsWith('Group avatar'), findsOneWidget);
    });
  });

  group('AppBadge', () {
    testWidgets('hides at zero and caps large counts', (tester) async {
      await tester.pumpWidget(_wrap(const AppBadge(count: 0)));
      expect(find.text('0'), findsNothing);

      await tester.pumpWidget(_wrap(const AppBadge(count: 120)));
      await tester.pumpAndSettle();
      expect(find.text('99+'), findsOneWidget);
    });
  });

  group('AppPrimaryButton', () {
    testWidgets('calls onPressed and exposes loading state', (tester) async {
      var taps = 0;
      await tester.pumpWidget(_wrap(
        AppPrimaryButton(
          label: 'Continue',
          onPressed: () => taps++,
        ),
      ));

      await tester.tap(find.text('Continue'));
      expect(taps, 1);

      await tester.pumpWidget(_wrap(
        const AppPrimaryButton(label: 'Continue', loading: true),
      ));
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
    });

    testWidgets('does not fire when disabled', (tester) async {
      var taps = 0;
      await tester.pumpWidget(_wrap(
        AppPrimaryButton(label: 'Disabled', onPressed: () => taps++),
      ));
      // A null onPressed disables the action.
      await tester.pumpWidget(_wrap(
        const AppPrimaryButton(label: 'Disabled'),
      ));
      await tester.tap(find.text('Disabled'));
      expect(taps, 0);
    });
  });

  group('AppConversationTile', () {
    testWidgets('renders unread, pinned and muted state and handles taps',
        (tester) async {
      var taps = 0;
      await tester.pumpWidget(_wrap(
        AppConversationTile(
          title: 'Design crew',
          preview: 'Alice: shipped the new polish ✨',
          time: '12:42',
          avatarName: 'Design crew',
          isGroup: true,
          unreadCount: 7,
          pinned: true,
          muted: true,
          onTap: () => taps++,
        ),
      ));
      await tester.pumpAndSettle();

      expect(find.text('Design crew'), findsOneWidget);
      expect(find.text('7'), findsOneWidget);
      expect(find.byIcon(Icons.push_pin_rounded), findsOneWidget);
      expect(find.byIcon(Icons.notifications_off_rounded), findsOneWidget);
      expect(_semanticsWith('pinned, muted'), findsOneWidget);

      await tester.tap(find.text('Design crew'));
      expect(taps, 1);
    });

    testWidgets('tolerates large text scales without overflow', (tester) async {
      await tester.pumpWidget(_wrap(
        AppConversationTile(
          title: 'A very long conversation name that should ellipsize',
          preview:
              'A very long preview that must not overflow the row when the user has a large text scale',
          time: 'Yesterday',
          unreadCount: 3,
        ),
        textScaler: const TextScaler.linear(1.5),
      ));
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.textContaining('A very long conversation'), findsOneWidget);
    });
  });

  group('AppEmptyState', () {
    testWidgets('renders an action for the empty conversation state',
        (tester) async {
      var started = 0;
      await tester.pumpWidget(_wrap(
        AppEmptyState(
          icon: Icons.forum_outlined,
          title: 'No conversations yet',
          message: 'Start a chat from Contacts.',
          action: AppTextButton(
            label: 'Find people',
            onPressed: () => started++,
          ),
        ),
      ));

      expect(find.text('No conversations yet'), findsOneWidget);
      await tester.tap(find.text('Find people'));
      expect(started, 1);
    });
  });

  group('AppTextField', () {
    testWidgets('shows label, inline error and toggles obscure text',
        (tester) async {
      final controller = TextEditingController();
      await tester.pumpWidget(_wrap(
        AppTextField(
          controller: controller,
          label: 'Password',
          hintText: 'Enter password',
          errorText: 'Too short',
          obscureText: true,
        ),
      ));

      expect(find.text('Password'), findsOneWidget);
      expect(find.text('Too short'), findsOneWidget);
      expect(find.byTooltip('Show password'), findsOneWidget);

      await tester.tap(find.byTooltip('Show password'));
      await tester.pump();
      expect(find.byTooltip('Hide password'), findsOneWidget);
      controller.dispose();
    });
  });

  group('Motion', () {
    testWidgets('renders children immediately with reduce motion',
        (tester) async {
      await tester.pumpWidget(_wrap(
        const AppFadeSlide(
          index: 5,
          child: Text('visible'),
        ),
        disableAnimations: true,
      ));
      await tester.pump();

      expect(find.text('visible'), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(AppFadeSlide),
          matching: find.byType(FadeTransition),
        ),
        findsNothing,
      );
    });
  });

  group('Theme tokens', () {
    test('builds Material 3 light and dark themes with brand transitions', () {
      expect(AppTheme.light.useMaterial3, isTrue);
      expect(AppTheme.dark.useMaterial3, isTrue);
      expect(AppTheme.light.colorScheme.primary, AppColors.brand);
      expect(
          AppTheme.light.pageTransitionsTheme.builders[TargetPlatform.android],
          isA<AppPageTransitionsBuilder>());
      expect(
          AppTheme.dark.pageTransitionsTheme.builders[TargetPlatform.android],
          isA<AppPageTransitionsBuilder>());
    });
  });
  group('AppConfirmDialog', () {
    testWidgets('returns true when confirmed', (tester) async {
      bool? result;
      await tester.pumpWidget(MaterialApp(
        theme: AppTheme.light,
        home: Scaffold(
          body: Builder(
            builder: (context) => AppTextButton(
              label: 'Ask',
              onPressed: () async {
                result = await AppConfirmDialog.show(
                  context,
                  title: 'Delete conversation?',
                  message: 'This cannot be undone.',
                  confirmLabel: 'Delete',
                  destructive: true,
                );
              },
            ),
          ),
        ),
      ));

      await tester.tap(find.text('Ask'));
      await tester.pumpAndSettle();
      expect(find.text('Delete conversation?'), findsOneWidget);

      await tester.tap(find.text('Delete'));
      await tester.pumpAndSettle();
      expect(result, isTrue);
    });
  });

  group('AppSkeleton', () {
    testWidgets('renders shimmer placeholders without animations running',
        (tester) async {
      await tester.pumpWidget(_wrap(
        const SizedBox(
          width: 320,
          height: 200,
          child: AppSkeletonList(itemCount: 3),
        ),
      ));
      await tester.pump();

      expect(find.byType(AppSkeletonBox), findsWidgets);
      expect(tester.takeException(), isNull);
    });
  });

  group('AppBrandBackdrop', () {
    testWidgets('renders the brand mark and content with reduce motion',
        (tester) async {
      await tester.pumpWidget(_wrap(
        const SizedBox(
          width: 320,
          height: 400,
          child: AppBrandBackdrop(
            animate: false,
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                AppBrandMark(size: 72),
                SizedBox(height: 12),
                Text('ZIM'),
              ],
            ),
          ),
        ),
      ));
      await tester.pump();

      expect(find.text('ZIM'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
