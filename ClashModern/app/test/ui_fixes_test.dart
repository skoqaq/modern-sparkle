import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:clashmodern/src/core/app_state.dart';
import 'package:clashmodern/src/views/profile_editor_view.dart';
import 'package:clashmodern/src/views/rule_menu_helper.dart';

import 'mocks.dart';

void main() {
  test(
    'extractHostFromAddr and classifyRuleTarget handle IPv4, IPv6, and domain',
    () {
      expect(extractHostFromAddr('1.2.3.4:443'), '1.2.3.4');
      expect(extractHostFromAddr('[2001:db8::1]:443'), '2001:db8::1');
      expect(extractHostFromAddr('2001:db8::1'), '2001:db8::1');
      expect(extractHostFromAddr('example.com:80'), 'example.com');

      expect(classifyRuleTarget('1.2.3.4'), (
        ruleType: 'IP-CIDR',
        payload: '1.2.3.4/32',
        isIp: true,
      ));
      expect(classifyRuleTarget('2001:db8::1'), (
        ruleType: 'IP-CIDR6',
        payload: '2001:db8::1/128',
        isIp: true,
      ));
      expect(classifyRuleTarget('example.com'), (
        ruleType: 'DOMAIN',
        payload: 'example.com',
        isIp: false,
      ));
      expect(classifyRuleTarget('localhost'), (
        ruleType: 'DOMAIN',
        payload: 'localhost',
        isIp: false,
      ));
    },
  );

  testWidgets(
    'CMFA More overflow menu opens and displays Mode/Sort/Providers',
    (tester) async {
      final h = await Harness.boot(
        tester,
        size: const Size(390, 844),
        android: true,
      );
      await h.app.selectPage(AppPage.proxies);
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('More'));
      await tester.pumpAndSettle();

      expect(find.text('Mode'), findsOneWidget);
      expect(find.text('Sort'), findsOneWidget);
      expect(find.text('Providers'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'GeneralView on Android renders DNS/Rules Override exactly once',
    (tester) async {
      final h = await Harness.boot(
        tester,
        size: const Size(390, 844),
        android: true,
      );
      await h.app.selectPage(AppPage.proxies);
      await h.app.selectPage(AppPage.general);
      await tester.pumpAndSettle();

      await tester.scrollUntilVisible(
        find.text('DNS Override (YAML)'),
        300,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();

      expect(find.text('DNS Override (YAML)'), findsOneWidget);
      expect(find.text('Rules Override (YAML)'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('ProfileEditorView opens provider-only group without crashing', (
    tester,
  ) async {
    final model = <String, dynamic>{
      'proxies': <dynamic>[
        <String, dynamic>{
          'name': 'HK-1',
          'type': 'ss',
          'server': 'a',
          'port': 1,
        },
      ],
      'proxy-groups': <dynamic>[
        <String, dynamic>{
          'name': 'Auto',
          'type': 'url-test',
          'use': ['provider-a'],
        },
      ],
      'rules': <dynamic>['MATCH,Auto'],
    };

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ProfileEditorView(
            model: model,
            rulesView: false,
            zh: false,
            onSave: (_) async {},
            onCancel: () {},
            onRefreshProvider: (_) async {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('HK-1'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'ProfileEditorView editing existing proxy preserves identity and saves',
    (tester) async {
      Map<String, dynamic>? saved;
      final model = <String, dynamic>{
        'proxies': <dynamic>[
          <String, dynamic>{
            'name': 'HK-1',
            'type': 'ss',
            'server': 'old.example.com',
            'port': 443,
          },
        ],
        'proxy-groups': <dynamic>[
          <String, dynamic>{
            'name': 'Select',
            'type': 'select',
            'proxies': <dynamic>['HK-1'],
          },
        ],
        'rules': <dynamic>['MATCH,Select'],
      };

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 900,
              height: 600,
              child: ProfileEditorView(
                model: model,
                rulesView: false,
                zh: false,
                onSave: (changes) async => saved = changes,
                onCancel: () {},
                onRefreshProvider: (_) async {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Tap the pool entry HK-1 to edit without renaming.
      await tester.tap(find.text('HK-1').first);
      await tester.pumpAndSettle();

      final serverField = find.widgetWithText(TextField, 'old.example.com');
      expect(serverField, findsOneWidget);
      await tester.enterText(serverField, 'new.example.com');
      await tester.tap(find.text('Save').last);
      await tester.pumpAndSettle();

      // Should not show "Enter a unique name."
      expect(find.text('Enter a unique name.'), findsNothing);
      expect((model['proxies'] as List).first['server'], 'new.example.com');
      expect(tester.takeException(), isNull);
      // Keep lint clean for saved callback.
      expect(saved, isNull);
    },
  );
}
