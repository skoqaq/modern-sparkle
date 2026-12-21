import 'package:cfw_native/main.dart'
    show CfwCoreMaintenanceBody, CfwSectionNavigator;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets(
    'Core maintenance view renders Chinese labels, inline update badge, and language selector',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(680, 480);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);

      var installed = false;
      var restarted = false;
      String? nextLang;

      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.light(useMaterial3: false),
          home: Scaffold(
            body: CfwCoreMaintenanceBody(
              chinese: true,
              busy: false,
              runningVersion: 'v1.19.34',
              availableTag: 'v1.20.0',
              canRestore: true,
              language: 'zh-CN',
              statusMessage: '可用版本 · v1.20.0',
              statusError: false,
              onCheckUpdates: () {},
              onInstallUpdate: () => installed = true,
              onRestoreCore: () {},
              onValidateConfig: () {},
              onRestartCore: () => restarted = true,
              onOpenLogs: () {},
              onOpenFolder: () {},
              onLinkProfiles: () {},
              onImportProfiles: () {},
              onLanguageChanged: (v) => nextLang = v,
            ),
          ),
        ),
      );

      expect(find.text('内核更新'), findsOneWidget);
      expect(find.text('内核与配置'), findsOneWidget);
      expect(find.text('运行中的内核 · Mihomo v1.19.34'), findsOneWidget);
      expect(find.text('可用版本 · v1.20.0'), findsNWidgets(2));
      expect(find.text('安装更新'), findsOneWidget);
      expect(find.text('回滚上一版本'), findsOneWidget);
      expect(find.text('关联订阅目录'), findsOneWidget);

      await tester.tap(find.text('安装更新'));
      await tester.pumpAndSettle();
      expect(installed, isTrue);

      await tester.tap(find.text('重启内核'));
      await tester.pumpAndSettle();
      expect(restarted, isTrue);

      await tester.tap(find.text('简体中文'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(MenuItemButton, 'English'));
      await tester.pumpAndSettle();
      expect(nextLang, 'en');
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Section navigator highlights active group and invokes selection',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(680, 480);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);

      int? picked;
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.light(useMaterial3: false),
          home: Scaffold(
            body: Stack(
              children: [
                CfwSectionNavigator(
                  labels: const ['Proxy', 'Auto', 'Fallback'],
                  activeIndex: 1,
                  onSelected: (i) => picked = i,
                ),
              ],
            ),
          ),
        ),
      );

      final activeText = tester.widget<Text>(find.text('A'));
      expect(
        activeText.style?.color,
        const Color(0xff41b883).withValues(alpha: .85),
      );

      await tester.tap(find.text('F'));
      await tester.pumpAndSettle();
      expect(picked, 2);
      expect(tester.takeException(), isNull);
    },
  );
}
