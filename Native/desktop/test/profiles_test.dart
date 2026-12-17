import 'package:cfw_native/main.dart'
    show cfwMenu, subscriptionMenu, CfwProfileEditor;
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const all = [
    'Open web page',
    'Edit',
    'Edit externally',
    'Update',
    'Show in folder',
    'Diff',
    'Proxies',
    'Rules',
    'Copy',
    'QRCode',
    'Parsers',
    'Run script',
    'Settings',
    'Delete',
  ];
  test(
    '0.20.21 subscription and local context menus use the original order and visibility',
    () {
      List<String> names(bool remote, bool home) => subscriptionMenu(
        remote: remote,
        home: home,
        chinese: false,
      ).map((e) => e.$3).toList();
      expect(names(true, true), all);
      expect(names(true, false), all.skip(1).toList());
      expect(names(false, false), [
        'Edit',
        'Edit externally',
        'Show in folder',
        'Proxies',
        'Rules',
        'Copy',
        'Run script',
        'Settings',
        'Delete',
      ]);
    },
  );
  testWidgets(
    'a clipped Chinese subscription menu can reach Delete by scrolling or keyboard',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(680, 480);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      String? selected;
      final entries = subscriptionMenu(remote: true, home: true, chinese: true);
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () async => selected = await cfwMenu(
                  context,
                  const Offset(650, 240),
                  entries,
                  chinese: true,
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.text('向下滚动查看更多'), findsOneWidget);
      await tester.tap(find.text('向下滚动查看更多'));
      await tester.pumpAndSettle();
      await tester.drag(find.byType(ListView), const Offset(0, -380));
      await tester.pumpAndSettle();
      await tester.tap(find.text('删除'));
      await tester.pumpAndSettle();
      expect(selected, 'delete');
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.end);
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(find.byType(ListView), findsNothing);
      expect(selected, 'delete');
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets(
    'rule editor filters without dropping hidden rules, moves and saves',
    (tester) async {
      final model = <String, dynamic>{
        'proxies': [],
        'proxy-groups': [],
        'rules': ['DOMAIN,example.test,DIRECT', 'MATCH,REJECT'],
      };
      Map<String, dynamic>? saved;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: CfwProfileEditor(
              model: model,
              rulesView: true,
              chinese: false,
              save: (m) async => saved = m,
              cancel: () {},
              refreshProvider: (_) async {},
            ),
          ),
        ),
      );
      await tester.enterText(find.byType(TextField), 'example');
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Move to bottom'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(saved?['rules'], ['MATCH,REJECT', 'DOMAIN,example.test,DIRECT']);
    },
  );
  testWidgets('graphical proxy editor drags a node into a group and saves', (
    tester,
  ) async {
    final model = <String, dynamic>{
      'proxies': [
        {
          'name': 'Example',
          'type': 'http',
          'server': '127.0.0.1',
          'port': 8080,
        },
      ],
      'proxy-groups': [
        {
          'name': 'Office',
          'type': 'select',
          'proxies': <dynamic>['DIRECT'],
        },
      ],
      'rules': ['MATCH,Office'],
    };
    Map<String, dynamic>? saved;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CfwProfileEditor(
            model: model,
            rulesView: false,
            chinese: false,
            save: (m) async => saved = m,
            cancel: () {},
            refreshProvider: (_) async {},
          ),
        ),
      ),
    );
    final origin = tester.getCenter(find.text('Example')),
        target = tester.getCenter(find.text('DIRECT').last);
    await tester.dragFrom(origin, target - origin);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(saved?['proxy-groups'][0]['proxies'], ['Example', 'DIRECT']);
  });
}
