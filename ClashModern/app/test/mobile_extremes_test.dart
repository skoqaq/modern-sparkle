import 'dart:ui' show Size;

import 'package:flutter_test/flutter_test.dart';

import 'package:clashmodern/src/core/app_state.dart';

import 'mocks.dart';

/// Small-phone and large-font extremes: 320dp logical width at 2.0 text
/// scale must render every mobile page without RenderFlex overflow
/// exceptions, in light and dark themes.
void main() {
  const pages = {
    AppPage.proxies: 'proxies',
    AppPage.connections: 'connections',
    AppPage.logs: 'logs',
    AppPage.rules: 'rules',
    AppPage.profiles: 'profiles',
    AppPage.settings: 'settings',
  };

  for (final dark in const [false, true]) {
    for (final entry in pages.entries) {
      testWidgets(
        '320dp at 2.0 text scale renders ${entry.key}'
        '${dark ? ' (dark)' : ''} without overflow',
        (tester) async {
          final h = await Harness.boot(
            tester,
            size: const Size(320, 640),
            android: true,
            dark: dark,
          );
          tester.platformDispatcher.textScaleFactorTestValue = 2.0;
          addTearDown(tester.platformDispatcher.clearAllTestValues);
          await tester.pumpAndSettle();

          expect(tester.takeException(), isNull,
              reason: 'mobile hub overflowed at 320dp/2.0x');

          await h.app.selectPage(entry.key);
          await tester.pumpAndSettle();

          expect(
            tester.takeException(),
            isNull,
            reason: '${entry.key} overflowed at 320dp/2.0x',
          );
        },
      );
    }
  }
}
