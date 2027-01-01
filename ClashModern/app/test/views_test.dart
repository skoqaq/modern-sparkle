import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:clashmodern/main.dart';
import 'package:clashmodern/src/core/app_state.dart';
import 'package:clashmodern/src/core/models.dart';
import 'package:clashmodern/src/core/platform_shell.dart';
import 'package:clashmodern/src/core/vpn_channel.dart';
import 'package:clashmodern/src/views/connections_view.dart';
import 'package:clashmodern/src/views/logs_view.dart';
import 'package:clashmodern/src/views/profiles_view.dart';
import 'package:clashmodern/src/views/proxies_view.dart';
import 'package:clashmodern/src/views/rules_view.dart';

import 'mocks.dart';

/// Per-view content coverage: every view renders real fixture data, its
/// actionable empty state when the core reports nothing, and the actionable
/// disconnected banner when an RPC fails — at desktop and mobile sizes.
void main() {
  group('populated data renders', () {
    testWidgets('Proxies shows groups and mode pill (desktop)', (tester) async {
      final h = await Harness.boot(tester);
      await h.app.selectPage(AppPage.proxies);
      await tester.pumpAndSettle();

      expect(find.byType(ProxiesView), findsOneWidget);
      expect(find.text('Auto (url-test)'), findsWidgets);
      expect(find.text('HK-Premium'), findsWidgets);
      expect(tester.takeException(), isNull);
    });

    testWidgets(
      'Locate selected proxy reaches a tile outside the cache extent',
      (tester) async {
        final names = [for (var i = 0; i < 80; i++) 'Node $i'];
        final proxies = <String, dynamic>{
          'proxies': <String, dynamic>{
            'GLOBAL': <String, dynamic>{
              'type': 'Selector',
              'now': 'Node 0',
              'all': ['Big'],
              'history': <dynamic>[],
            },
            'Big': <String, dynamic>{
              'type': 'Selector',
              'now': 'Node 79',
              'all': names,
              'history': <dynamic>[],
            },
            for (final n in names)
              n: <String, dynamic>{
                'type': 'Shadowsocks',
                'history': <dynamic>[],
              },
          },
        };
        final h = await Harness.boot(tester, proxies: proxies);
        await h.app.selectPage(AppPage.proxies);
        await tester.pumpAndSettle();

        // Only the group header's "now" label exists; the selected tile itself
        // is far outside the viewport's cache extent so its element is not built.
        final selected = find.text('Node 79', skipOffstage: false);
        expect(selected, findsOneWidget);
        await tester.tap(find.byIcon(Icons.my_location).first);
        await tester.pumpAndSettle();

        expect(selected, findsNWidgets(2));
        final tile = tester.getRect(selected.last);
        expect(tile.top, greaterThanOrEqualTo(0));
        expect(tile.bottom, lessThanOrEqualTo(603));
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('Profiles shows catalog entries (desktop)', (tester) async {
      final h = await Harness.boot(tester);
      await h.app.selectPage(AppPage.profiles);
      await tester.pumpAndSettle();

      expect(find.byType(ProfilesView), findsOneWidget);
      expect(find.text('Home.yaml'), findsOneWidget);
      expect(find.text('Local node list'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('Logs shows parsed log rows (desktop)', (tester) async {
      final h = await Harness.boot(tester);
      await h.app.selectPage(AppPage.logs);
      await tester.pumpAndSettle();
      await h.tick(tester);

      expect(find.byType(LogsView), findsOneWidget);
      expect(find.textContaining('example0.com'), findsWidgets);
      expect(tester.takeException(), isNull);
    });

    testWidgets('Connections shows live rows and totals (desktop)', (
      tester,
    ) async {
      final h = await Harness.boot(tester);
      await h.app.selectPage(AppPage.connections);
      await tester.pumpAndSettle();
      await h.tick(tester);

      expect(find.byType(ConnectionsView), findsOneWidget);
      expect(find.textContaining('example0.com'), findsWidgets);
      // Total ↑/↓ header readouts in tabular figures.
      expect(find.textContaining('1.0 MB'), findsWidgets);
      expect(tester.takeException(), isNull);
    });

    testWidgets('Rules shows rules and provider chips (desktop)', (
      tester,
    ) async {
      final h = await Harness.boot(tester);
      await h.app.selectPage(AppPage.rules);
      await tester.pumpAndSettle();

      expect(find.byType(RulesView), findsOneWidget);
      expect(find.text('google.com'), findsOneWidget);
      expect(find.text('Rule Providers'), findsOneWidget);
      expect(find.text('adblock-mrs'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('mobile 390x844 renders every view without overflow', (
      tester,
    ) async {
      final h = await Harness.boot(tester, size: const Size(390, 844));

      final checks = <AppPage, Finder>{
        AppPage.proxies: find.text('Auto (url-test)'),
        AppPage.profiles: find.text('Home.yaml'),
        AppPage.logs: find.textContaining('example0.com'),
        AppPage.connections: find.textContaining('example0.com'),
        AppPage.rules: find.text('google.com'),
      };
      for (final entry in checks.entries) {
        await h.app.selectPage(entry.key);
        await tester.pumpAndSettle();
        expect(
          entry.value,
          findsWidgets,
          reason: '${entry.key.name} content missing at mobile size',
        );
        expect(tester.takeException(), isNull);
      }
    });
  });

  group('empty states', () {
    testWidgets('all data views show actionable empty states', (tester) async {
      final h = await Harness.boot(tester, empty: true);

      const expectations = <AppPage, String>{
        AppPage.proxies: 'No proxy groups in active profile',
        AppPage.profiles: 'No profiles yet',
        AppPage.logs: 'No logs recorded',
        AppPage.connections: 'No active connections',
        AppPage.rules: 'No active rules loaded',
      };
      for (final entry in expectations.entries) {
        await h.app.selectPage(entry.key);
        await tester.pumpAndSettle();
        expect(
          find.text(entry.value),
          findsOneWidget,
          reason: 'missing empty state for ${entry.key.name}',
        );
        expect(tester.takeException(), isNull);
      }
    });

    testWidgets('rules empty state offers Clear filter after searching', (
      tester,
    ) async {
      final h = await Harness.boot(tester, empty: true);
      await h.app.selectPage(AppPage.rules);
      await tester.pumpAndSettle();

      h.app.setRuleSearch('nomatch');
      await tester.pumpAndSettle();
      expect(find.text('Clear filter'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('error and disconnected states', () {
    testWidgets('failed RPC surfaces the actionable disconnected banner', (
      tester,
    ) async {
      final h = await Harness.boot(tester, failMethods: {'traffic-totals'});

      // poll() fails -> state.connected flips false and the banner appears.
      await tester.pumpAndSettle();
      expect(h.app.connected, isFalse);
      expect(find.byKey(const ValueKey('error-banner')), findsOneWidget);
      // CoreRpcException text is mapped to the friendly banner message.
      expect(
        find.textContaining('The core is not responding.'),
        findsOneWidget,
      );
      expect(find.textContaining('engine unreachable'), findsNothing);
      expect(find.text('Retry'), findsOneWidget);
      expect(find.text('View Logs'), findsOneWidget);
      expect(find.text('Diagnostics'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('banner clears once the core reconnects', (tester) async {
      final h = await Harness.boot(tester, failMethods: {'traffic-totals'});
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('error-banner')), findsOneWidget);

      h.core.failMethods.remove('traffic-totals');
      await h.app.poll();
      await tester.pumpAndSettle();
      expect(h.app.connected, isTrue);
      expect(find.byKey(const ValueKey('error-banner')), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('boot failure shows the boot error page with Retry', (
      tester,
    ) async {
      final core = FailingOpenCoreClient();
      final app = AppState(
        core: core,
        shell: NoopPlatformShell(),
        vpn: VpnChannel(androidOverride: false),
        cli: const CliOptions(homeDir: 'C:/clashmodern-test/home'),
        isAndroidOverride: false,
        isWindowsOverride: false,
        isLinuxOverride: false,
      );
      await app.initialize();
      addTearDown(app.dispose);

      await tester.pumpWidget(ClashModernApp(app: app, autoInitialize: false));
      await tester.pumpAndSettle();

      expect(find.text('ModernSparkle failed to start'), findsOneWidget);
      expect(find.text('Retry'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('Core offers merge-and-link for an independent profile copy', (
      tester,
    ) async {
      final state = <String, dynamic>{
        ...stateFixture(),
        'profiles': r'C:\Users\Test\AppData\Roaming\ClashModern\profiles',
        'profilesLinked': false,
        'legacyProfiles': r'C:\Users\Test\.config\clash\profiles',
        'profilesLinkPrompt': true,
      };
      final h = await Harness.boot(tester, state: state);
      await h.app.selectPage(AppPage.core);
      await tester.pumpAndSettle();
      expect(find.text('Independent copy'), findsOneWidget);
      expect(find.text('Merge & Link'), findsOneWidget);
      await tester.ensureVisible(find.text('Merge & Link'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Merge & Link'));
      await tester.pumpAndSettle();
      expect(h.core.calls, contains('link-default-profiles'));
      expect(find.text('Shared'), findsOneWidget);
      expect(find.text('Merge & Link'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('Core prompt can be dismissed once', (tester) async {
      final state = <String, dynamic>{
        ...stateFixture(),
        'profilesLinked': false,
        'legacyProfiles': r'C:\Users\Test\.config\clash\profiles',
        'profilesLinkPrompt': true,
      };
      final h = await Harness.boot(tester, state: state);
      await h.app.selectPage(AppPage.core);
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Not now'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Not now'));
      await tester.pumpAndSettle();
      expect(h.core.calls, contains('dismiss-profiles-link'));
      expect(find.text('Merge & Link'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });
}

/// A core client whose engine-open step fails, exercising the boot error page.
class FailingOpenCoreClient extends MockCoreClient {
  @override
  Future<void> open({
    required String homeDir,
    required String legacyDir,
    required String coreBin,
    required String platformMode,
  }) async {
    throw Exception('simulated engine open failure');
  }
}
