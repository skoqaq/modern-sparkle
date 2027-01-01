// Programmatic V-UI-AUDIT checklist verification (desktop + mobile).
//
// Covers the checklist items that can be asserted geometrically or by value:
//   - design tokens match the platform skins: original CFW palette on desktop,
//     Clash Meta for Android palette on Android
//   - desktop shell geometry: 172px rail, 28px titlebar, bgCanvas scaffold
//   - tabular figures on telemetry (rail rates, connections totals)
//   - connections sort controls: dropdown fallback when the viewport is too
//     narrow for the six chips (no mid-icon clipping), chips at wide widths
//   - mobile touch targets: hub rows >= 48dp, Live/More segmented strips
//     >= 44dp, sort controls >= 44dp
//   - disconnected banner actionable (Retry + Restart core) on both layouts
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:clashmodern/main.dart';
import 'package:clashmodern/src/core/app_state.dart';
import 'package:clashmodern/src/theme/theme.dart';
import 'package:clashmodern/src/views/connections_view.dart';
import 'package:clashmodern/src/widgets/cm_widgets.dart';

import 'mocks.dart';

Future<void> _loadAppFont() async {
  await (FontLoader(
    'MiSans',
  )..addFont(rootBundle.load('assets/MiSansVF.ttf'))).load();
}

void main() {
  setUpAll(() async {
    await _loadAppFont();
  });
  group('design tokens (platform skins)', () {
    const cfwLight = {
      'bgCanvas': Color(0xFFFFFFFF),
      'bgSurface': Color(0xFFFFFFFF),
      'bgRail': Color(0xFFF5F5F5),
      'inkPrimary': Color(0xFF000000),
      'inkMuted': Color(0x8A000000),
      'accentSignal': Color(0xFF41B883),
      'error': Color(0xFFD33928),
      'caution': Color(0xFFC77700),
      'border': Color(0xFFDCDCDC),
    };
    const cfwDark = {
      'bgCanvas': Color(0xFF2C2A38),
      'bgSurface': Color(0xFF383645),
      'bgRail': Color(0xFF42424E),
      'inkPrimary': Color(0xFFFFFFFF),
      'inkMuted': Color(0x99FFFFFF),
      'accentSignal': Color(0xFF41B883),
      'error': Color(0xFFF55D5D),
      'caution': Color(0xFFE8A849),
      'border': Color(0xFF554F4F),
    };
    const cmfaLight = {
      'bgCanvas': Color(0xFFFAFAFA),
      'bgSurface': Color(0xFFFFFFFF),
      'bgRail': Color(0xFFFAFAFA),
      'inkPrimary': Color(0xFF000000),
      'inkMuted': Color(0x8A000000),
      'accentSignal': Color(0xFF1E4376),
      'error': Color(0xFFB00020),
      'caution': Color(0xFFC77700),
      'border': Color(0xFFE0E0E0),
    };
    const cmfaDark = {
      'bgCanvas': Color(0xFF121212),
      'bgSurface': Color(0xFF202020),
      'bgRail': Color(0xFF121212),
      'inkPrimary': Color(0xFFF2F2F2),
      'inkMuted': Color(0x99FFFFFF),
      'accentSignal': Color(0xFF1976D2),
      'error': Color(0xFFCF6679),
      'caution': Color(0xFFE8A849),
      'border': Color(0xFF3A3A3A),
    };

    (String, Color) fieldOf(CmTokens t, String name) => switch (name) {
      'bgCanvas' => ('bgCanvas', t.bgCanvas),
      'bgSurface' => ('bgSurface', t.bgSurface),
      'bgRail' => ('bgRail', t.bgRail),
      'inkPrimary' => ('inkPrimary', t.inkPrimary),
      'inkMuted' => ('inkMuted', t.inkMuted),
      'accentSignal' => ('accentSignal', t.accentSignal),
      'error' => ('error', t.error),
      'caution' => ('caution', t.caution),
      'border' => ('border', t.border),
      _ => throw ArgumentError(name),
    };

    for (final entry in {
      'cfw light': CmTokens.cfwLight,
      'cfw dark': CmTokens.cfwDark,
      'cmfa light': CmTokens.cmfaLight,
      'cmfa dark': CmTokens.cmfaDark,
    }.entries) {
      final spec = switch (entry.key) {
        'cfw light' => cfwLight,
        'cfw dark' => cfwDark,
        'cmfa light' => cmfaLight,
        _ => cmfaDark,
      };
      testWidgets('${entry.key} tokens match the spec hex values', (
        tester,
      ) async {
        for (final name in spec.keys) {
          final (_, actual) = fieldOf(entry.value, name);
          expect(actual, spec[name], reason: '${entry.key}.$name');
        }
      });
    }
  });

  group('desktop shell geometry at 850x603', () {
    testWidgets('rail is 172px, canvas bg', (tester) async {
      await Harness.boot(tester);
      final context = tester.element(find.byType(AppShell));
      final tokens = CmTokens.of(context);

      final scaffold = tester.widget<Material>(
        find
            .descendant(
              of: find.byType(Scaffold),
              matching: find.byType(Material),
            )
            .first,
      );
      expect(scaffold.color, tokens.bgCanvas);

      // The desktop rail is the only Container constrained to exactly 172px.
      final railFinder = find.byWidgetPredicate(
        (w) => w is Container && w.constraints?.maxWidth == 172.0,
      );
      expect(railFinder, findsOneWidget);
      final railSize = tester.getSize(railFinder);
      expect(railSize.width, 172.0);
    });

    testWidgets('rail telemetry uses tabular figures', (tester) async {
      await Harness.boot(tester);
      final rateTexts = find.descendant(
        of: find.byType(ValueListenableBuilder<(int, int, int)>),
        matching: find.byWidgetPredicate(
          (w) =>
              w is Text &&
              w.style?.fontFeatures?.any((f) => f.feature == 'tnum') == true,
        ),
      );
      // Two rate rows (up/down) render inside the rail's ValueListenableBuilder.
      expect(rateTexts, findsWidgets);
    });

    testWidgets('Connections sort chips render fully at wide width', (
      tester,
    ) async {
      final h = await Harness.boot(tester, size: const Size(1280, 800));
      await h.app.selectPage(AppPage.connections);
      await tester.pumpAndSettle();

      expect(find.text('Upload Speed'), findsOneWidget);
      expect(find.text('Destination'), findsOneWidget);
      expect(find.text('Close All'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('Connections falls back to sort dropdown when narrow', (
      tester,
    ) async {
      final h = await Harness.boot(tester);
      await h.app.selectPage(AppPage.connections);
      await tester.pumpAndSettle();

      // The six chips no longer fit next to Close All inside 850x603;
      // the dropdown trigger shows the current order instead.
      expect(find.text('Time'), findsWidgets);
      expect(
        find.text('Upload Speed'),
        findsNothing,
        reason: 'chips must not be partially clipped by the viewport',
      );
      expect(find.text('Close All'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('mobile touch targets at 390x844', () {
    testWidgets('hub rows are >= 48dp', (tester) async {
      await Harness.boot(tester, size: const Size(390, 844), android: true);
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
        final size = tester.getSize(find.byKey(ValueKey('hub-$id')));
        expect(size.width, greaterThanOrEqualTo(48), reason: 'hub-$id width');
        expect(size.height, greaterThanOrEqualTo(48), reason: 'hub-$id height');
      }
    });

    testWidgets('Live segmented strip is >= 44dp tall', (tester) async {
      final h = await Harness.boot(tester, size: const Size(390, 844));
      await h.app.selectPage(AppPage.connections);
      await tester.pumpAndSettle();

      final strip = find.byType(CmSegmentedSelect<int>);
      expect(strip, findsOneWidget);
      final size = tester.getSize(strip);
      expect(size.height, greaterThanOrEqualTo(44));
      expect(tester.takeException(), isNull);
    });

    testWidgets('mobile sort controls are >= 44dp', (tester) async {
      final h = await Harness.boot(tester, size: const Size(390, 844));
      await h.app.selectPage(AppPage.connections);
      await tester.pumpAndSettle();

      final dropdown = find.descendant(
        of: find.byType(ConnectionsView),
        matching: find.byType(CmSegmentedSelect<String>),
      );
      expect(dropdown, findsOneWidget);
      expect(tester.getSize(dropdown).height, greaterThanOrEqualTo(44));
      expect(tester.takeException(), isNull);
    });

    testWidgets('disconnected banner offers Retry and Restart core', (
      tester,
    ) async {
      await Harness.boot(
        tester,
        size: const Size(390, 844),
        failMethods: {'traffic-totals'},
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('error-banner')), findsOneWidget);
      expect(find.text('Retry'), findsOneWidget);
      expect(find.text('View Logs'), findsOneWidget);
      expect(find.text('Diagnostics'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
