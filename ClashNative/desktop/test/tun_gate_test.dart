import 'package:cfw_native/tun_gate.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('TUN on requires a healthy service', () {
    expect(canTurnTunOn(serviceHealthy: false), isFalse);
    expect(canTurnTunOn(serviceHealthy: true), isTrue);
  });
}
