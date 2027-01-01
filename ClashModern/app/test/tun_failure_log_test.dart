import 'package:clashmodern/src/core/tun_failure_log.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('isWindowsTunStartFailureLog matches Wintun failures', () {
    expect(
      isWindowsTunStartFailureLog(
        'level=error msg="Start TUN listening error: access is denied"',
      ),
      isTrue,
    );
    expect(isWindowsTunStartFailureLog('wintun.dll not found'), isTrue);
    expect(isWindowsTunStartFailureLog('level=info msg="Start initial provider"'), isFalse);
  });
}