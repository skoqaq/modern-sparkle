import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:clashmodern/src/core/app_state.dart';
import 'package:clashmodern/src/views/core_view.dart';
import 'package:clashmodern/src/views/settings_view.dart';
import 'package:clashmodern/src/widgets/cm_widgets.dart';

import 'mocks.dart';

/// Settings (schema-driven) and Core (maintenance) view behaviour.
void main() {
  group('Settings view', () {
    testWidgets('phone uses one settings label and schema defaults', (
      tester,
    ) async {
      final h = await Harness.boot(tester, size: const Size(390, 844));
      await h.app.selectPage(AppPage.settings);
      await tester.pumpAndSettle();
      expect(find.text('Settings'), findsOneWidget);
      expect(find.text('13 px'), findsOneWidget);
      await h.app.selectPage(AppPage.core);
      await tester.pumpAndSettle();
      expect(find.text('Independent copy'), findsOneWidget);
      expect(find.textContaining('Shared with CFW'), findsNothing);
    });

    testWidgets('renders schema groups with all row types (desktop)', (
      tester,
    ) async {
      final h = await Harness.boot(tester);
      await h.app.selectPage(AppPage.settings);
      await tester.pumpAndSettle();

      expect(find.byType(SettingsView), findsOneWidget);
      final card = find
          .ancestor(
            of: find.text('Settings Editor'),
            matching: find.byType(CmSurface),
          )
          .first;
      final index = find.descendant(
        of: find.byType(CmSectionNavigator),
        matching: find.byType(SingleChildScrollView),
      );
      expect(tester.getRect(card).right, lessThan(tester.getRect(index).left));
      // Group cards from the schema fixture. "General" also appears in the
      // desktop rail label, so scope this finder to the view itself.
      expect(
        find.descendant(
          of: find.byType(SettingsView),
          matching: find.text('General'),
        ),
        findsOneWidget,
      );
      expect(find.text('Appearance'), findsOneWidget);
      expect(find.text('Shortcuts'), findsOneWidget);
      expect(find.text('Mixin'), findsOneWidget);
      // Row widgets.
      expect(find.text('Settings Editor'), findsOneWidget);
      expect(find.text('Notifications'), findsOneWidget);
      expect(find.text('Editor Font Size'), findsOneWidget);
      // Windows-only group is filtered out on the neutral test platform.
      expect(find.text('System Proxy'), findsNothing);
      // Conditional row hidden unless editor=Custom.
      expect(find.text('Custom Editor Command'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('toggling a switch persists via the setting RPC', (
      tester,
    ) async {
      final h = await Harness.boot(tester);
      await h.app.selectPage(AppPage.settings);
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('switch:randomMixedPort')));
      await tester.pumpAndSettle();

      expect(h.app.settings['randomMixedPort'], isTrue);
      expect(h.core.calls.where((m) => m == 'setting'), isNotEmpty);
      expect(tester.takeException(), isNull);
    });

    testWidgets('search filter narrows groups by item names', (tester) async {
      final h = await Harness.boot(tester);
      await h.app.selectPage(AppPage.settings);
      await tester.pumpAndSettle();

      await tester.enterText(find.byType(TextField).first, 'Font');
      await tester.pumpAndSettle();

      expect(find.text('Appearance'), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(SettingsView),
          matching: find.text('General'),
        ),
        findsNothing,
      );
      expect(tester.takeException(), isNull);

      // A search matching nothing shows the actionable empty state.
      await tester.enterText(find.byType(TextField).first, 'zzz-nomatch');
      await tester.pumpAndSettle();
      expect(find.text('No matching settings'), findsOneWidget);
      expect(find.text('Clear filter'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('reset all asks for confirmation before resetting', (
      tester,
    ) async {
      final h = await Harness.boot(tester);
      await h.app.selectPage(AppPage.settings);
      await tester.pumpAndSettle();

      // The footer card sits below the fold at 850x603.
      await tester.ensureVisible(find.text('Reset all'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Reset all'));
      await tester.pumpAndSettle();
      expect(
        find.text('Reset all settings to their default values?'),
        findsOneWidget,
      );

      await tester.tap(find.text('Reset'));
      await tester.pumpAndSettle();
      expect(h.core.calls, contains('reset-preferences'));
      expect(tester.takeException(), isNull);
    });
  });

  group('Core view', () {
    testWidgets('shows version, maintenance rows, subconverter and language', (
      tester,
    ) async {
      final h = await Harness.boot(tester);
      await h.app.selectPage(AppPage.core);
      await tester.pumpAndSettle();

      expect(find.byType(CoreView), findsOneWidget);
      expect(find.text('Mihomo core'), findsOneWidget);
      expect(find.text('v1.19.34'), findsWidgets);
      expect(find.text('Validate Config'), findsOneWidget);
      expect(find.text('Restart Core'), findsOneWidget);
      expect(find.text('Flush FakeIP'), findsOneWidget);
      expect(find.text('Flush DNS'), findsOneWidget);
      expect(find.text('Subscription Converter'), findsOneWidget);
      expect(find.text('Language'), findsOneWidget);
      expect(find.text('English'), findsOneWidget);
      expect(find.textContaining('MiSans'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('check updates calls the core', (tester) async {
      final h = await Harness.boot(tester);
      await h.app.selectPage(AppPage.core);
      await tester.pumpAndSettle();

      await tester.tap(find.text('Check updates'));
      await tester.pumpAndSettle();

      expect(h.core.calls, contains('check-core'));
      expect(tester.takeException(), isNull);
    });

    testWidgets('validate config calls validate and shows success', (
      tester,
    ) async {
      final h = await Harness.boot(tester);
      await h.app.selectPage(AppPage.core);
      await tester.pumpAndSettle();

      await tester.tap(find.text('Validate'));
      await tester.pumpAndSettle();

      expect(h.core.calls, contains('validate'));
      expect(find.text('Configuration is valid'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('language switch flips the language preference', (
      tester,
    ) async {
      final h = await Harness.boot(tester);
      await h.app.selectPage(AppPage.core);
      await tester.pumpAndSettle();

      // The language card sits below the fold at 850x603.
      await tester.ensureVisible(find.text('简体中文'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('简体中文'));
      await tester.pumpAndSettle();

      expect(h.app.settings['language'], 'zh-CN');
      expect(tester.takeException(), isNull);
    });
  });
}
