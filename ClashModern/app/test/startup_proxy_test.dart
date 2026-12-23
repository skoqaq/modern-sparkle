import 'package:clashmodern/src/core/app_state.dart';
import 'package:clashmodern/src/core/models.dart';
import 'package:clashmodern/src/core/platform_shell.dart';
import 'package:clashmodern/src/core/vpn_channel.dart';
import 'package:flutter_test/flutter_test.dart';

import 'mocks.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final status in [false, true, 'false', 'true']) {
    test('initialization reads proxy status once for $status', () async {
      final core = MockCoreClient(proxyStatus: status);
      final app = AppState(
        core: core,
        shell: NoopPlatformShell(),
        vpn: VpnChannel(androidOverride: false),
        cli: const CliOptions(homeDir: 'test-home', legacyDir: 'test-legacy'),
        isAndroidOverride: false,
      );
      addTearDown(app.dispose);

      await app.initialize();

      expect(app.bootError, isEmpty);
      expect(
        core.calls.where((method) => method == 'proxy-status'),
        hasLength(1),
      );
      expect(app.systemProxy, status == true || status == 'true');
    });
  }
}
