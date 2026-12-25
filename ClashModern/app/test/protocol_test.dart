import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:clashmodern/src/core/protocol.dart';

String _readRegistry() {
  for (final path in ['../core/protocol.json', 'core/protocol.json']) {
    final file = File(path);
    if (file.existsSync()) return file.readAsStringSync();
  }
  fail('protocol.json not found from ${Directory.current.path}');
}

void main() {
  test('generated Dart registry matches core/protocol.json', () {
    final doc = jsonDecode(_readRegistry()) as Map<String, dynamic>;
    final methods = doc['methods'] as Map<String, dynamic>;
    expect(rpcRegistry.keys.toList(), methods.keys.toList());
    expect(
      Rpc.all.length,
      methods.length,
      reason: 'regenerate with ClashModern/tools/gen_protocol.py',
    );
    for (final entry in methods.entries) {
      final expected = entry.value as Map<String, dynamic>;
      final actual = rpcRegistry[entry.key]!;
      expect(actual.result, expected['result'], reason: entry.key);
      final expectedArgs = expected['args'] as Map<String, dynamic>;
      expect(actual.args.keys.toList(), expectedArgs.keys.toList());
      for (final arg in expectedArgs.entries) {
        expect(
          actual.args[arg.key],
          arg.value,
          reason: '${entry.key}.${arg.key}',
        );
      }
      expect(Rpc.all, contains(entry.key));
    }
    expect(Rpc.all.toSet(), methods.keys.toSet());
  });

  test('every registry method has a typed wrapper in protocol.dart', () {
    final methods =
        (jsonDecode(_readRegistry()) as Map<String, dynamic>)['methods']
            as Map<String, dynamic>;
    final source = File('lib/src/core/protocol.dart').readAsStringSync();
    final constRe = RegExp(r"static const (\w+) = '([a-z][a-z0-9-]*)';");
    final consts = <String, String>{
      for (final match in constRe.allMatches(source))
        match.group(2)!: match.group(1)!,
    };
    for (final method in methods.keys) {
      final name = consts[method];
      expect(name, isNotNull, reason: 'missing Rpc constant for $method');
      final callRe = RegExp('call\\(\\s*Rpc\\.$name\\b');
      expect(
        callRe.hasMatch(source),
        isTrue,
        reason: 'missing typed wrapper for $method',
      );
    }
  });

  test('mock switch cases are all registered methods', () {
    final mock = File('test/mocks.dart').readAsStringSync();
    final caseRe = RegExp(r"case\s+'([a-z][a-z0-9-]*)'\s*:");
    final matches = caseRe.allMatches(mock).toList();
    expect(matches.length, greaterThanOrEqualTo(20));
    for (final match in matches) {
      final name = match.group(1)!;
      expect(rpcRegistry.containsKey(name), isTrue, reason: name);
    }
  });

  test('app sources use typed RPC wrappers, not raw method strings', () {
    final rawCall = RegExp(r'''core\.call\(\s*['"]([a-z][a-z0-9-]*)['"]''');
    for (final entity in Directory('lib').listSync(recursive: true)) {
      if (entity is! File || !entity.path.endsWith('.dart')) continue;
      if (entity.path.endsWith('src/core/protocol.dart')) continue;
      final source = entity.readAsStringSync();
      for (final match in rawCall.allMatches(source)) {
        fail('${entity.path}: raw RPC call ${match.group(1)}; use CoreRpc');
      }
    }
  });
}
