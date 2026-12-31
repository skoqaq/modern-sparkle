import 'package:flutter_test/flutter_test.dart';

import 'package:clashmodern/src/core/build_info.dart';

void main() {
  test('BuildInfo formats version with optional commit hash', () {
    expect(BuildInfo.format(''), 'v2027.01.001');
    expect(BuildInfo.format('a1b2c3d'), 'v2027.01.001+a1b2c3d');

    const envCommit = BuildInfo.commit;
    expect(
      BuildInfo.displayVersion,
      envCommit.isEmpty ? 'v2027.01.001' : 'v2027.01.001+$envCommit',
    );
  });
}
