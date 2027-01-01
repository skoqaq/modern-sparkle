import 'package:clashmodern/src/core/allow_lan_gate.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('confirm only when enabling Allow LAN', () {
    expect(shouldConfirmAllowLanEnable(next: true, current: false), isTrue);
    expect(shouldConfirmAllowLanEnable(next: false, current: true), isFalse);
    expect(shouldConfirmAllowLanEnable(next: true, current: true), isFalse);
  });
}
