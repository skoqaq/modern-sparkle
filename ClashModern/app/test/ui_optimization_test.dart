import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:clashmodern/main.dart';
import 'package:clashmodern/src/core/app_state.dart';
import 'package:clashmodern/src/core/models.dart';
import 'package:clashmodern/src/core/platform_shell.dart';
import 'package:clashmodern/src/core/vpn_channel.dart';
import 'package:clashmodern/src/widgets/cm_widgets.dart';

import 'mocks.dart';

class _DeferredOpenCore extends MockCoreClient {
  _DeferredOpenCore({super.state});

  final openGate = Completer<void>();

  @override
  Future<void> open({
    required String homeDir,
    required String legacyDir,
    required String coreBin,
    required String platformMode,
  }) async {
    await openGate.future;
    await super.open(
      homeDir: homeDir,
      legacyDir: legacyDir,
      coreBin: coreBin,
      platformMode: platformMode,
    );
  }
}

class _RecordingTrayShell extends NoopPlatformShell {
  _RecordingTrayShell() : super(desktopSemantics: true);

  bool? lastHasError;
  bool? lastTunActive;
  Color? lastAccent;
  String? lastTooltip;

  @override
  Future<String?> writeGeneratedTrayIcon({
    required String homeDir,
    required List<String> parts,
    required String speedText,
    required String modeChar,
    required String customText,
    required bool transparent,
    required Color foreground,
    required Color accent,
    bool hasError = false,
    bool tunActive = false,
  }) async {
    lastHasError = hasError;
    lastTunActive = tunActive;
    lastAccent = accent;
    return '$homeDir/tray-status.ico';
  }

  @override
  Future<void> setTrayIcon(String iconPath, {String? tooltip}) async {
    lastTooltip = tooltip;
  }
}

class _MutableCore extends MockCoreClient {
  _MutableCore({required Json state}) : _mutable = state, super(state: state);
  final Json _mutable;

  @override
  Future<Json> state() async => Map<String, dynamic>.from(_mutable);
}

void main() {
  testWidgets('MaterialApp sets restorationScopeId to modernsparkle', (
    tester,
  ) async {
    await Harness.boot(tester);
    final mat = tester.widget<MaterialApp>(find.byType(MaterialApp));
    expect(mat.restorationScopeId, 'modernsparkle');
  });

  testWidgets('Desktop cold start shows skeleton and Connecting before core opens', (
    tester,
  ) async {
    final core = _DeferredOpenCore(state: stateFixture());
    final shell = _RecordingTrayShell();
    await tester.pumpWidget(
      ClashModernApp(
        core: core,
        shell: shell,
        vpn: VpnChannel(androidOverride: false),
        cli: const CliOptions(homeDir: 'test-home', legacyDir: 'test-legacy'),
      ),
    );
    await tester.pump();

    expect(find.byType(CmStatusCapsule), findsOneWidget);
    expect(find.text('Connecting to core…'), findsOneWidget);
    expect(find.text('Connecting'), findsOneWidget);

    core.openGate.complete();
    await tester.pumpAndSettle();

    expect(find.text('Connecting to core…'), findsNothing);
    expect(find.text('Running'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  test('refreshTrayIcon passes semantic colors/badges and ModernSparkle tooltip', () async {
    final state = stateFixture();
    state['settings'] = <String, dynamic>{
      ...state['settings'] as Json,
      'tun': <String, dynamic>{'enable': false},
      'mode': 'rule',
    };
    final core = _MutableCore(state: state);
    final shell = _RecordingTrayShell();
    final app = AppState(
      core: core,
      shell: shell,
      vpn: VpnChannel(androidOverride: false),
      cli: const CliOptions(homeDir: 'test-home', legacyDir: 'test-legacy'),
      isAndroidOverride: false,
      isWindowsOverride: true,
      isLinuxOverride: false,
    );
    addTearDown(app.dispose);
    await app.initialize();
    await app.refreshTrayIcon();

    expect(shell.lastHasError, isFalse);
    expect(shell.lastTunActive, isFalse);
    expect(shell.lastTooltip, contains('ModernSparkle'));

    // Enable TUN -> green badge/accent
    (state['settings'] as Json)['tun'] = <String, dynamic>{'enable': true};
    await app.syncState();
    await app.refreshTrayIcon();
    expect(shell.lastTunActive, isTrue);
    expect(shell.lastAccent, const Color(0xFF16A34A));

    // Disconnect -> red error badge/accent
    state['connected'] = false;
    await app.syncState();
    await app.refreshTrayIcon();
    expect(shell.lastHasError, isTrue);
    expect(shell.lastAccent, const Color(0xFFD33928));
  });

  test('exportDiagnostics writes a redacted diagnostics file', () async {
    final tmp = Directory.systemTemp.createTempSync('ms-diag-test-');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final state = stateFixture();
    state['home'] = tmp.path;
    state['settings'] = <String, dynamic>{
      ...state['settings'] as Json,
      'coreSecret': 'super-secret-value',
    };
    final core = MockCoreClient(state: state);
    final app = AppState(
      core: core,
      shell: NoopPlatformShell(desktopSemantics: true),
      vpn: VpnChannel(androidOverride: false),
      cli: CliOptions(homeDir: tmp.path, legacyDir: tmp.path),
      isAndroidOverride: false,
      isWindowsOverride: true,
      isLinuxOverride: false,
    );
    addTearDown(app.dispose);
    await app.initialize();

    final outPath = await app.exportDiagnostics();
    final content = File(outPath).readAsStringSync();
    expect(content, contains('ModernSparkle Diagnostics'));
    expect(content, isNot(contains('super-secret-value')));
    expect(content, contains('[REDACTED]'));
  });

  testWidgets('Proxies density toggle switches compact and comfortable', (
    tester,
  ) async {
    final h = await Harness.boot(tester);
    await h.app.selectPage(AppPage.proxies);
    await tester.pumpAndSettle();

    expect(h.app.proxyDensity, 'compact');
    await tester.tap(find.byKey(const ValueKey('proxy-density-toggle')));
    await tester.pumpAndSettle();
    expect(h.app.proxyDensity, 'comfortable');
  });

  testWidgets('Android thumb dock opens quick node sheet without overflow at 320dp/2.0x', (
    tester,
  ) async {
    await Harness.boot(
      tester,
      size: const Size(320, 568),
      android: true,
      textScale: 2.0,
    );

    final vpnBtn = find.byKey(const ValueKey('thumb-dock-vpn'));
    final modeBtn = find.byKey(const ValueKey('thumb-dock-mode'));
    final nodeBtn = find.byKey(const ValueKey('thumb-dock-node'));
    expect(vpnBtn, findsOneWidget);
    expect(modeBtn, findsOneWidget);
    expect(nodeBtn, findsOneWidget);
    expect(tester.getSize(vpnBtn).height, greaterThanOrEqualTo(48));
    expect(tester.getSize(modeBtn).height, greaterThanOrEqualTo(48));
    expect(tester.getSize(nodeBtn).height, greaterThanOrEqualTo(48));
    expect(tester.takeException(), isNull);

    await tester.tap(nodeBtn);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
}
