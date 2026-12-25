import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:clashmodern/main.dart';
import 'package:clashmodern/src/core/app_state.dart';
import 'package:clashmodern/src/theme/theme.dart';
import 'package:clashmodern/src/views/connections_view.dart';
import 'package:clashmodern/src/views/core_view.dart';
import 'package:clashmodern/src/views/general_view.dart';
import 'package:clashmodern/src/views/logs_view.dart';
import 'package:clashmodern/src/views/profiles_view.dart';
import 'package:clashmodern/src/views/proxies_view.dart';
import 'package:clashmodern/src/views/rules_view.dart';
import 'package:clashmodern/src/views/settings_view.dart';

import 'mocks.dart';

void main() {
  testWidgets('app boots to the General view at desktop size', (tester) async {
    await Harness.boot(tester);

    expect(find.byType(GeneralView), findsOneWidget);
    expect(find.byKey(const ValueKey('rail-general')), findsOneWidget);
    expect(find.byKey(const ValueKey('rail-core')), findsOneWidget);
    expect(find.text('Allow LAN'), findsOneWidget);
    expect(find.text('ClashModern'), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'desktop rail navigates to all 8 pages without overflow at 850x603',
    (tester) async {
      final h = await Harness.boot(tester);

      const pages = <AppPage, Type>{
        AppPage.proxies: ProxiesView,
        AppPage.profiles: ProfilesView,
        AppPage.logs: LogsView,
        AppPage.connections: ConnectionsView,
        AppPage.rules: RulesView,
        AppPage.settings: SettingsView,
        AppPage.core: CoreView,
      };
      for (final entry in pages.entries) {
        await tester.tap(find.byKey(ValueKey('rail-${entry.key.name}')));
        await tester.pumpAndSettle();
        expect(find.byType(entry.value), findsOneWidget);
        expect(tester.takeException(), isNull);
      }

      await tester.tap(find.byKey(const ValueKey('rail-general')));
      await tester.pumpAndSettle();
      expect(h.app.page, AppPage.general);
      expect(find.byType(GeneralView), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('titlebar buttons exist and pin toggles app state', (
    tester,
  ) async {
    final h = await Harness.boot(tester);

    expect(find.byKey(const ValueKey('titlebar-pin')), findsOneWidget);
    expect(find.byKey(const ValueKey('titlebar-max')), findsOneWidget);
    expect(find.byKey(const ValueKey('titlebar-close')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('titlebar-pin')));
    await tester.pumpAndSettle();
    expect(h.app.pinned, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('rail shows live telemetry and session timer', (tester) async {
    await Harness.boot(tester);

    // Tabular telemetry header: ↑/↓ rows in the rail.
    expect(find.text('↑'), findsOneWidget);
    expect(find.text('↓'), findsOneWidget);
    // Session clock from runTimeFormat pattern hh : mm : ss.
    expect(find.text('00 : 00 : 00'), findsOneWidget);
    // Connection pulse starts as connected (mock reports connected).
    expect(find.text('Connected'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('light theme uses the canvas token', (tester) async {
    await Harness.boot(tester, dark: false);

    final context = tester.element(find.byType(AppShell));
    expect(
      Theme.of(context).scaffoldBackgroundColor,
      const Color(0xFFFFFFFF),
    );
    expect(CmTokens.of(context).isDark, isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('dark theme renders General, Profiles and Proxies', (
    tester,
  ) async {
    final h = await Harness.boot(tester, dark: true);

    final context = tester.element(find.byType(AppShell));
    expect(Theme.of(context).scaffoldBackgroundColor, const Color(0xFF2C2A38));
    expect(CmTokens.of(context).isDark, isTrue);

    for (final page in [AppPage.profiles, AppPage.proxies]) {
      await h.app.selectPage(page);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('mobile hub renders status card and live entries at 390x844', (
    tester,
  ) async {
    await Harness.boot(tester, size: const Size(390, 844));

    // The mock core is connected, so the progressive entries are disclosed.
    const ids = [
      'status',
      'proxies',
      'profiles',
      'connections',
      'rules',
      'logs',
      'general',
      'settings',
      'core',
    ];
    for (final id in ids) {
      expect(
        find.byKey(ValueKey('hub-$id')),
        findsOneWidget,
        reason: 'hub-$id',
      );
    }
    // No desktop rail and no page body while the hub is up.
    expect(find.byKey(const ValueKey('rail-core')), findsNothing);
    expect(find.byType(GeneralView), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('mobile hub reaches every view without overflow at 390x844', (
    tester,
  ) async {
    final h = await Harness.boot(tester, size: const Size(390, 844));

    await tester.tap(find.byKey(const ValueKey('hub-proxies')));
    await tester.pumpAndSettle();
    expect(find.byType(ProxiesView), findsOneWidget);
    expect(tester.takeException(), isNull);

    // Back returns to the hub, which is the only way to reach Profiles.
    await tester.tap(find.byKey(const ValueKey('mobile-back')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('hub-status')), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.tap(find.byKey(const ValueKey('hub-profiles')));
    await tester.pumpAndSettle();
    expect(find.byType(ProfilesView), findsOneWidget);
    expect(tester.takeException(), isNull);

    // Live group: segmented Connections / Logs / Rules.
    await h.app.selectPage(AppPage.connections);
    await tester.pumpAndSettle();
    expect(find.byType(ConnectionsView), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.tap(find.text('Logs'));
    await tester.pumpAndSettle();
    expect(find.byType(LogsView), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.tap(find.text('Rules'));
    await tester.pumpAndSettle();
    expect(find.byType(RulesView), findsOneWidget);
    expect(tester.takeException(), isNull);

    // More group: segmented Settings / Core.
    await h.app.selectPage(AppPage.settings);
    await tester.pumpAndSettle();
    expect(find.byType(SettingsView), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.tap(find.text('Core'));
    await tester.pumpAndSettle();
    expect(find.byType(CoreView), findsOneWidget);
    expect(tester.takeException(), isNull);

    await h.app.selectPage(AppPage.general);
    await tester.pumpAndSettle();
    expect(find.byType(GeneralView), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('mobile hub shows mode and active profile as card subtitles', (
    tester,
  ) async {
    await Harness.boot(tester, size: const Size(390, 844));

    // Mode on the Proxies card subtitle (rule mode via displayChoice).
    expect(find.text('Rule'), findsWidgets);
    // Active profile name on the Profiles card subtitle.
    expect(find.text('Home.yaml'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
