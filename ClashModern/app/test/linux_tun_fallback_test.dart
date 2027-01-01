import 'package:clashmodern/src/core/linux_platform_hints.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('isLinuxTunStartFailureLog matches mihomo TUN permission errors', () {
    expect(
      isLinuxTunStartFailureLog(
        'time="2027-01-01T23:28:52+08:00" level=error msg="Start TUN listening error: configure tun interface: operation not permitted"',
      ),
      isTrue,
    );
    expect(
      isLinuxTunStartFailureLog(
        'configure tun interface: operation not permitted',
      ),
      isTrue,
    );
    expect(
      isLinuxTunStartFailureLog('level=info msg="Start initial compatible provider Proxy"'),
      isFalse,
    );
  });

  test('friendlyLinuxServiceError maps TUN cap_net_admin errors', () {
    const raw =
        'Start TUN listening error: configure tun interface: operation not permitted (cap_net_admin required)';
    final en = friendlyLinuxServiceError(raw, zh: false);
    final zh = friendlyLinuxServiceError(raw, zh: true);
    expect(en, isNotNull);
    expect(en, contains('cap_net_admin'));
    expect(zh, isNotNull);
    expect(zh, contains('cap_net_admin'));
  });
}
