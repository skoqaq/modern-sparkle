import 'package:clashmodern/src/core/tun_gate.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('desktop TUN on requires a healthy service', () {
    expect(canTurnTunOn(serviceHealthy: false), isFalse);
    expect(canTurnTunOn(serviceHealthy: true), isTrue);
    expect(canTurnTunOn(serviceHealthy: false, android: true), isTrue);
  });
}
