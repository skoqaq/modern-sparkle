import 'package:flutter_test/flutter_test.dart';

import 'package:clashmodern/src/core/build_info.dart';

void main() {
  test('BuildInfo formats version with optional commit hash', () {
    expect(BuildInfo.format(''), 'v2026.12');
    expect(BuildInfo.format('a1b2c3d'), 'v2026.12+a1b2c3d');

    const envCommit = BuildInfo.commit;
    expect(
      BuildInfo.displayVersion,
      envCommit.isEmpty ? 'v2026.12' : 'v2026.12+$envCommit',
    );
  });
}
