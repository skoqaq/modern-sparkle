import 'package:clashmodern/src/core/tray_clicks.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('single click toggles after the double-click window', () {
    fakeAsync((async) {
      var singles = 0;
      var doubles = 0;
      final gate = TrayClickGate();
      gate.onMouseDown(onSingle: () => singles++, onDouble: () => doubles++);
      async.elapse(const Duration(milliseconds: 280));
      expect(singles, 1);
      expect(doubles, 0);
      gate.dispose();
    });
  });

  test('second click inside the window is show, not two toggles', () {
    fakeAsync((async) {
      var singles = 0;
      var doubles = 0;
      final gate = TrayClickGate();
      gate.onMouseDown(onSingle: () => singles++, onDouble: () => doubles++);
      async.elapse(const Duration(milliseconds: 100));
      gate.onMouseDown(onSingle: () => singles++, onDouble: () => doubles++);
      async.elapse(const Duration(milliseconds: 280));
      expect(singles, 0);
      expect(doubles, 1);
      gate.dispose();
    });
  });
}
