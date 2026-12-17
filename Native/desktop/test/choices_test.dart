import 'package:cfw_native/main.dart' show CfwSelect;
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  Future<void> showChoices(
    WidgetTester tester, {
    required ValueNotifier<String> value,
    required List<String> options,
    required double width,
    bool dropdown = false,
    bool dark = false,
  }) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(680, 480);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    await tester.pumpWidget(
      MaterialApp(
        theme: dark
            ? ThemeData.dark(useMaterial3: false)
            : ThemeData.light(useMaterial3: false),
        home: Scaffold(
          body: Align(
            alignment: Alignment.bottomRight,
            child: SizedBox(
              width: width,
              child: ValueListenableBuilder<String>(
                valueListenable: value,
                builder: (context, selected, _) => CfwSelect<String>(
                  value: selected,
                  items: options,
                  label: (v) => v,
                  onChanged: (v) => value.value = v,
                  dropdown: dropdown,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  testWidgets(
    'bottom-edge dropdown stays visible and Escape keeps the old value',
    (tester) async {
      final value = ValueNotifier('English');
      await showChoices(
        tester,
        value: value,
        options: ['English', '简体中文'],
        width: 98,
        dropdown: true,
      );
      final trigger = tester.getRect(find.byType(TextButton));
      await tester.tap(find.byType(TextButton));
      await tester.pumpAndSettle();
      final menuItem = tester.getRect(
        find.widgetWithText(MenuItemButton, '简体中文'),
      );
      expect(menuItem.bottom, lessThanOrEqualTo(trigger.top + 1));
      expect(menuItem.left, greaterThanOrEqualTo(0));
      expect(menuItem.right, lessThanOrEqualTo(680));
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.byType(MenuItemButton), findsNothing);
      expect(value.value, 'English');

      await tester.tap(find.byType(TextButton));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(MenuItemButton, '简体中文'));
      await tester.pumpAndSettle();
      expect(value.value, '简体中文');
      expect(find.byType(MenuItemButton), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'narrow grouped choices open with the keyboard and start on the current item',
    (tester) async {
      final value = ValueNotifier('按延迟排序');
      await showChoices(
        tester,
        value: value,
        options: ['默认顺序', '按延迟排序', '按节点名称排序'],
        width: 120,
        dark: true,
      );
      expect(find.byType(TextButton), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pumpAndSettle();
      expect(find.byType(MenuItemButton), findsNWidgets(3));
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(value.value, '按节点名称排序');
      expect(find.byType(MenuItemButton), findsNothing);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.pumpAndSettle();
      expect(find.byType(MenuItemButton), findsNWidgets(3));
      await tester.tapAt(const Offset(50, 50));
      await tester.pumpAndSettle();
      expect(find.byType(MenuItemButton), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'full-width CFW segments allow pointer, arrow and end-key selection',
    (tester) async {
      final value = ValueNotifier('Default');
      await showChoices(
        tester,
        value: value,
        options: ['Default', 'Submenu', 'Hidden'],
        width: 380,
      );
      expect(find.byType(TextButton), findsNothing);
      await tester.tap(find.text('Submenu'));
      await tester.pumpAndSettle();
      expect(value.value, 'Submenu');
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await tester.pumpAndSettle();
      expect(value.value, 'Default');
      await tester.sendKeyEvent(LogicalKeyboardKey.end);
      await tester.pumpAndSettle();
      expect(value.value, 'Hidden');
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pumpAndSettle();
      expect(value.value, 'Default');
      expect(tester.takeException(), isNull);
    },
  );
}
