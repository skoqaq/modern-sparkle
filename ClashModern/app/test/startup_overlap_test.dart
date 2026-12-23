import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:clashmodern/main.dart';
import 'package:clashmodern/src/core/models.dart';
import 'package:clashmodern/src/core/platform_shell.dart';
import 'package:clashmodern/src/core/vpn_channel.dart';

import 'mocks.dart';

class _GatedCore extends MockCoreClient {
  _GatedCore({super.state});

  final openGate = Completer<void>();
  final openStarted = Completer<void>();

  @override
  Future<void> open({
    required String homeDir,
    required String legacyDir,
    required String coreBin,
    required String platformMode,
  }) async {
    openStarted.complete();
    await openGate.future;
    await super.open(
      homeDir: homeDir,
      legacyDir: legacyDir,
      coreBin: coreBin,
      platformMode: platformMode,
    );
  }
}

class _GatedShell extends NoopPlatformShell {
  _GatedShell() : super(desktopSemantics: true);

  final windowGate = Completer<void>();
  final windowStarted = Completer<void>();
  bool hidden = false;

  @override
  Future<void> initializeWindow({
    required bool startInTray,
    required bool dark,
    required Color backgroundColor,
  }) async {
    windowStarted.complete();
    await windowGate.future;
  }

  @override
  Future<void> hideWindow() async {
    hidden = true;
  }
}

void main() {
  testWidgets('window creation overlaps core open and gates startup hiding', (
    tester,
  ) async {
    final state = stateFixture();
    state['settings'] = <String, dynamic>{
      ...state['settings'] as Json,
      'hideAfterStartup': true,
      'hideTrayIcon': false,
    };
    final core = _GatedCore(state: state);
    final shell = _GatedShell();

    await tester.pumpWidget(
      ClashModernApp(
        core: core,
        shell: shell,
        vpn: VpnChannel(androidOverride: false),
        cli: const CliOptions(homeDir: 'test-home', legacyDir: 'test-legacy'),
      ),
    );
    await tester.pump();

    await shell.windowStarted.future;
    await core.openStarted.future;
    expect(shell.hidden, isFalse);

    core.openGate.complete();
    await tester.pump();
    expect(shell.hidden, isFalse, reason: 'hide must wait for window creation');

    shell.windowGate.complete();
    await tester.pumpAndSettle();
    expect(shell.hidden, isTrue);
    expect(find.text('Settings Editor'), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });
}
