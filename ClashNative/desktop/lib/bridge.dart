import 'dart:async';
import 'dart:convert';
import 'dart:io';

typedef Json = Map<String, dynamic>;

class Bridge {
  static Future<bool> startsInTray() async {
    final env = Platform.environment;
    final base = Platform.isWindows
        ? env['APPDATA']
        : env['XDG_CONFIG_HOME'] ??
              (env['HOME'] == null ? null : '${env['HOME']}/.config');
    final dir =
        env['CFW_NATIVE_HOME'] ?? (base == null ? null : '$base/CFW Native');
    if (dir == null) return false;
    // The Go bridge persists the two launch flags as top-level YAML booleans.
    try {
      final prefs = await File('$dir/settings.yaml').readAsString();
      bool enabled(String key) => RegExp(
        '^$key:[ \\t]*true[ \\t]*(?:#.*)?\\r?\$',
        multiLine: true,
      ).hasMatch(prefs);
      return enabled('hideAfterStartup') && !enabled('hideTrayIcon');
    } on FileSystemException {
      return false;
    }
  }

  void Function(int)? onGeoProgress;
  void Function(String method)? onTimeout;
  Process? _child;
  final _requests = <int, Completer<dynamic>>{};
  int _id = 0;
  Future<void>? _starting;
  bool _closing = false;
  String diagnostics = '';
  // Core downloads and database updates outlive the default request budget.
  static const _slowMethods = {'update-core', 'update-mmdb'};

  Future<void> start() {
    final running = _starting;
    if (running != null || _closing) return running ?? Future.value();
    return _starting = _spawn();
  }

  Future<void> _spawn() async {
    try {
      final dir = File(Platform.resolvedExecutable).parent.path;
      final binary =
          Platform.environment['CFW_BRIDGE'] ??
          '$dir/native/cfw-bridge${Platform.isWindows ? '.exe' : ''}';
      final args = <String>[];
      for (final entry in {
        'CFW_NATIVE_HOME': 'home',
        'CFW_LEGACY_HOME': 'legacy',
        'CFW_CORE': 'core',
        'CFW_SYSTEM': 'system',
      }.entries) {
        final value = Platform.environment[entry.key];
        if (value != null) args.addAll(['--${entry.value}', value]);
      }
      final child = await Process.start(binary, args);
      _child = child;
      child.stdout
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .listen((line) {
            final msg = jsonDecode(line) as Json;
            if (msg['event'] == 'geo-progress') {
              onGeoProgress?.call(msg['value'] as int);
              return;
            }
            final waiter = _requests.remove(msg['id']);
            if (waiter == null) return;
            if (msg['error'] != null) {
              waiter.completeError(StateError(msg['error']));
            } else {
              waiter.complete(msg['result']);
            }
          }, onError: (Object error) => _fail(error.toString()));
      child.stderr.transform(const Utf8Decoder(allowMalformed: true)).listen((
        s,
      ) {
        diagnostics += s;
        if (diagnostics.length > 8192) {
          diagnostics = diagnostics.substring(diagnostics.length - 8192);
        }
      });
      child.exitCode.then((code) {
        _child = null;
        _starting = null;
        _fail('Core manager exited ($code). $diagnostics');
      });
    } catch (error) {
      _starting = null;
      rethrow;
    }
  }

  void _fail(String msg) {
    for (final c in _requests.values) {
      if (!c.isCompleted) c.completeError(StateError(msg));
    }
    _requests.clear();
  }

  Future<dynamic> call(String method, [Json args = const {}]) {
    final child = _child;
    if (child == null || _closing) {
      return Future.error(StateError('Core manager unavailable. $diagnostics'));
    }
    final id = ++_id;
    final c = Completer<dynamic>();
    _requests[id] = c;
    child.stdin.writeln(jsonEncode({'id': id, 'method': method, 'args': args}));
    return c.future.timeout(
      _slowMethods.contains(method)
          ? const Duration(minutes: 10)
          : const Duration(seconds: 90),
      onTimeout: () {
        _requests.remove(id);
        onTimeout?.call(method);
        throw TimeoutException('ui-rpc timeout: $method');
      },
    );
  }

  Future<void> stop() async {
    _closing = true;
    try {
      await _starting;
    } catch (_) {
      return;
    }
    final child = _child;
    if (child == null) return;
    // EOF lets the bridge finish any in-flight write, restore the proxy and stop Mihomo.
    try {
      await child.stdin.close();
    } on IOException {
      // The bridge may already have exited.
    }
    try {
      await child.exitCode.timeout(const Duration(seconds: 8));
    } on TimeoutException {
      // A stuck core update or bridge must never leave a hidden zombie process.
      child.kill();
      try {
        await child.exitCode.timeout(const Duration(seconds: 3));
      } on TimeoutException {
        child.kill(ProcessSignal.sigkill);
      }
    }
  }
}
