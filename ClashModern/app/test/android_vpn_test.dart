import 'package:clashmodern/src/core/app_state.dart';
import 'package:clashmodern/src/core/models.dart';
import 'package:clashmodern/src/core/platform_shell.dart';
import 'package:clashmodern/src/core/vpn_channel.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'mocks.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('clashmodern/vpn');

  late List<MethodCall> vpnCalls;

  setUp(() {
    vpnCalls = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          vpnCalls.add(call);
          switch (call.method) {
            case 'requestVpnPermission':
              return true;
            case 'getSystemDns':
              return <String>['8.8.8.8'];
            case 'getVpnState':
              return <String, dynamic>{
                'active': false,
                'controllerEndpoint': '',
                'coreSecret': '',
                'startedAt': 0,
                'homeDir': '/data/home',
              };
            case 'startVpn':
              final args = Map<String, dynamic>.from(call.arguments as Map);
              return <String, dynamic>{
                'active': true,
                'controllerEndpoint': '127.0.0.1:17890',
                'coreSecret': (args['coreSecret'] ?? '').toString(),
                'startedAt': 1,
                'homeDir': (args['homeDir'] ?? '').toString(),
              };
            case 'stopVpn':
              return null;
            default:
              return null;
          }
        });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  AppState androidApp(MockCoreClient core) {
    return AppState(
      core: core,
      shell: NoopPlatformShell(desktopSemantics: false),
      vpn: VpnChannel(channel: channel, androidOverride: true),
      cli: const CliOptions(homeDir: '/data/home', legacyDir: ''),
      isAndroidOverride: true,
      isWindowsOverride: false,
      isLinuxOverride: false,
    );
  }

  test('toggleAndroidVpn starts the tunnel with the stored secret', () async {
    final state = stateFixture();
    (state['settings'] as Json)['coreSecret'] = 'stored-secret';
    final core = MockCoreClient(state: state);
    final app = androidApp(core);
    addTearDown(app.dispose);

    await app.initialize();
    await app.toggleAndroidVpn();

    expect(app.vpnActive, isTrue);
    expect(core.calls, contains('android-render-runtime'));
    expect(core.calls, contains('android-vpn-state'));
    final start = vpnCalls.lastWhere((c) => c.method == 'startVpn');
    final args = Map<String, dynamic>.from(start.arguments as Map);
    expect(args['coreSecret'], 'stored-secret');
    expect(args['homeDir'], 'C:/clashmodern-test/home');
  });

  test('renewCoreSecret restarts a live VPN with the new secret', () async {
    final state = stateFixture();
    (state['settings'] as Json)['coreSecret'] = 'old-secret';
    final core = MockCoreClient(state: state);
    final app = androidApp(core);
    addTearDown(app.dispose);

    await app.initialize();
    await app.toggleAndroidVpn();
    expect(app.vpnActive, isTrue);

    await app.renewCoreSecret();

    expect(core.calls, contains('renew-secret'));
    expect(vpnCalls.where((c) => c.method == 'stopVpn'), isNotEmpty);
    final starts = vpnCalls.where((c) => c.method == 'startVpn').toList();
    expect(starts, hasLength(2));
    final restarted = Map<String, dynamic>.from(starts.last.arguments as Map);
    expect(restarted['coreSecret'], 'renewed-secret');
    expect(app.vpnActive, isTrue);
  });
}
