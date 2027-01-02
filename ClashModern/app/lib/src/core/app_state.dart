import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';

import 'core_client.dart';
import 'linux_platform_hints.dart';
import 'tun_failure_log.dart';
import 'models.dart';
import 'platform_shell.dart';
import 'protocol.dart';
import 'vpn_channel.dart';

enum AppPage {
  general,
  proxies,
  profiles,
  logs,
  connections,
  rules,
  settings,
  core,
}

class AppState extends ChangeNotifier {
  AppState({
    required this.core,
    required this.shell,
    required this.vpn,
    this.cli = const CliOptions(),
    bool? isAndroidOverride,
    bool? isWindowsOverride,
    bool? isLinuxOverride,
    DateTime Function()? nowOverride,
  }) : isAndroid = isAndroidOverride ?? Platform.isAndroid,
       isWindows = isWindowsOverride ?? Platform.isWindows,
       isLinux = isLinuxOverride ?? Platform.isLinux,
       _now = nowOverride ?? DateTime.now;

  static const int maxUiLogRows = 250;
  static const int maxConnectionPageRows = 100;

  final CoreClient core;
  final PlatformShell shell;
  final VpnChannel vpn;
  final CliOptions cli;
  final bool isAndroid;
  final bool isWindows;
  final bool isLinux;
  final DateTime Function() _now;

  DateTime get now => _now();

  late final DateTime startedAt = _now();
  final ValueNotifier<(int up, int down, int elapsed)> rates =
      ValueNotifier<(int, int, int)>((0, 0, 0));

  StreamSubscription<Json>? _eventSub;
  Timer? _pollTimer;
  Timer? _trayScriptTimer;
  Timer? _connDebounce;
  Timer? _downloadResetTimer;

  bool _initialized = false;
  bool _disposed = false;
  bool _exiting = false;
  bool _polling = false;
  bool _busy = false;
  bool _hidden = false;
  bool _appPaused = false;
  bool _pinned = false;
  bool _maximized = false;
  bool _systemProxy = false;
  bool _serviceHealthy = false;
  bool _vpnActive = false;
  bool _subconverterRunning = false;
  bool _subconverterAvailable = false;
  String _subconverterUrl = '';

  AppPage _page = AppPage.general;
  bool _sortingMenu = false;

  String _bootError = '';
  AppAlert? _alert;
  String _proxyDensity = 'compact';
  String _lastDownloadUrl = '';
  String _lastTrayStateKey = '';
  String _statusToast = '';
  String? _availableCoreTag;
  String _coreStatusMessage = '';
  bool _coreStatusError = false;
  int? _geoProgress;

  Json _state = {};
  List<Json> _schema = [];
  Json _groups = {};
  Json _connections = {};
  List<String> _logs = [];
  List<String>? _previousLogBatch;
  int _logCursor = 0;
  List<Json> _rules = [];
  Map<String, Json> _ruleProviders = {};
  Json _profileTimes = {};

  // Active editor sub-state inside Profiles
  Json? _editorModel;
  String _editingProfileId = '';
  bool _editingRules = false;

  // Filters & view state
  String _proxySearch = '';
  bool _showProxySearch = false;
  final Set<String> collapsedGroups = {};
  final Set<String> hideTimeoutGroups = {};
  final Set<String> refreshingProfiles = {};
  final Set<String> testingNodes = {};
  String _downloadButtonState = 'idle'; // idle | loading | success | error
  String _trayScriptText = '';

  String _logSearch = '';
  bool _logsStopped = false;
  String _logLevelFilter = 'info';

  String _connSearch = '';
  bool _connPaused = false;
  String _connSort = 'Time';
  int _connOffset = 0;

  String _ruleSearch = '';

  int _up = 0;
  int _down = 0;
  int _prevUp = 0;
  int _prevDown = 0;
  int _prevTimeMs = 0;
  int _pollCount = 0;

  // Getters
  bool get initialized => _initialized;
  bool get booting => !_initialized && _bootError.isEmpty;
  bool get busy => _busy;
  bool get exiting => _exiting;
  bool get hidden => _hidden;
  bool get appPaused => _appPaused;
  bool get isVisible => !_hidden && !_appPaused && !_exiting;
  bool get pinned => _pinned;
  bool get maximized => _maximized;
  bool get systemProxy => _systemProxy;
  bool get serviceHealthy => _serviceHealthy;
  bool get vpnActive => _vpnActive;
  bool get subconverterRunning => _subconverterRunning;
  bool get subconverterAvailable => _subconverterAvailable;
  String get subconverterUrl => _subconverterUrl;

  AppPage get page => _page;
  bool get sortingMenu => _sortingMenu;

  String get bootError => _bootError;
  String get proxyDensity => _proxyDensity;
  AppAlert? get activeAlert {
    if (_alert != null) return _alert;
    if (_initialized && !connected && (!isAndroid || _vpnActive)) {
      return AppAlert(
        code: 'core',
        summary: coreError.isEmpty
            ? tr('Not connected to the core process.', '未连接到内核进程。')
            : coreError,
        detail: coreError,
        dismissible: false,
        timestamp: _now(),
      );
    }
    return null;
  }

  ({String group, String node, int latency})? get primarySelectedProxy {
    final mode = (settings['mode'] ?? 'rule').toString();
    if (mode == 'direct') return null;
    MapEntry<String, dynamic>? picked;
    if (mode == 'global') {
      final g = _groups['GLOBAL'];
      if (g is Map && g['all'] is List) {
        picked = MapEntry('GLOBAL', g);
      }
    } else {
      final order = (_groups['GLOBAL']?['all'] as List? ?? const [])
          .map((e) => e.toString());
      for (final k in order) {
        final v = _groups[k];
        if (v is Map &&
            v['all'] is List &&
            v['hidden'] != true &&
            v['type'] == 'Selector') {
          picked = MapEntry(k, v);
          break;
        }
      }
      if (picked == null) {
        for (final entry in _groups.entries) {
          final v = entry.value;
          if (entry.key != 'GLOBAL' &&
              v is Map &&
              v['all'] is List &&
              v['hidden'] != true &&
              v['type'] == 'Selector') {
            picked = MapEntry(entry.key, v);
            break;
          }
        }
      }
    }
    if (picked == null) return null;
    final node = (picked.value['now'] ?? '').toString();
    if (node.isEmpty) return null;
    final h = _groups[node]?['history'] as List? ?? const [];
    final delay = h.isEmpty ? 0 : ((h.last['delay'] as num?)?.toInt() ?? 0);
    return (group: picked.key, node: node, latency: delay);
  }

  String get statusToast => _statusToast;
  String? get availableCoreTag => _availableCoreTag;
  String get coreStatusMessage => _coreStatusMessage;
  bool get coreStatusError => _coreStatusError;
  int? get geoProgress => _geoProgress;

  Json get state => _state;
  Json get settings => (_state['settings'] as Json?) ?? const {};
  Json get catalog => (_state['catalog'] as Json?) ?? const {};
  List<dynamic> get files => (catalog['files'] as List?) ?? const [];
  List<Json> get schema => _schema;
  Json get groups => _groups;
  Json get connections => _connections;
  List<String> get logs => _logs;
  List<Json> get rules => _rules;
  Map<String, Json> get ruleProviders => _ruleProviders;
  Json get profileTimes => _profileTimes;

  Json? get editorModel => _editorModel;
  String get editingProfileId => _editingProfileId;
  bool get editingRules => _editingRules;

  String get proxySearch => _proxySearch;
  bool get showProxySearch => _showProxySearch;
  String get downloadButtonState => _downloadButtonState;
  String get logSearch => _logSearch;
  bool get logsStopped => _logsStopped;
  String get logLevelFilter => _logLevelFilter;
  String get connSearch => _connSearch;
  bool get connPaused => _connPaused;
  String get connSort => _connSort;
  int get connOffset => _connOffset;
  String get ruleSearch => _ruleSearch;
  int get pollCount => _pollCount;

  bool get zh => settings['language'] == 'zh-CN';
  bool get connected => _state['connected'] == true;
  String get coreError => (_state['error'] ?? '').toString();
  String get coreVersion =>
      (_state['version']?['version'] ?? '').toString().trim();
  String get profilesPath => (_state['profiles'] ?? '').toString();
  bool get profilesLinked => _state['profilesLinked'] == true;
  String get legacyProfiles => (_state['legacyProfiles'] ?? '').toString();
  bool get profilesLinkPrompt => _state['profilesLinkPrompt'] == true;

  String tr(String en, String cn) => zh ? cn : en;

  String? get activeProfileId {
    final idx = (catalog['index'] as num?)?.toInt() ?? -1;
    if (idx < 0 || idx >= files.length) return null;
    return (files[idx]['time'] ?? '').toString();
  }

  String get activeProfileName {
    final idx = (catalog['index'] as num?)?.toInt() ?? -1;
    if (idx < 0 || idx >= files.length) return tr('None', '无');
    return (files[idx]['name'] ?? files[idx]['time'] ?? '').toString();
  }

  Future<String> _resolveDefaultHomeDir() async {
    if (cli.homeDir != null) return cli.homeDir!;
    final env = Platform.environment;
    if (isAndroid) {
      if ((env['CFW_MODERN_HOME'] ?? '').trim().isNotEmpty) {
        return env['CFW_MODERN_HOME']!.trim();
      }
      if (vpn.isSupported) {
        final snap = await vpn.getVpnState();
        if (snap.homeDir.isNotEmpty) return snap.homeDir;
      }
      return 'clashmodern';
    }
    final base = isWindows
        ? env['APPDATA']
        : (env['XDG_CONFIG_HOME'] ??
              (env['HOME'] == null ? null : '${env['HOME']}/.config'));
    return base == null
        ? 'ClashModern'
        : '$base${Platform.pathSeparator}ClashModern';
  }

  Future<String> _resolveDefaultLegacyDir() async {
    if (cli.legacyDir != null) return cli.legacyDir!;
    final env = Platform.environment;
    final home = env['USERPROFILE'] ?? env['HOME'];
    if (home == null || home.isEmpty) return '';
    return '$home${Platform.pathSeparator}.config${Platform.pathSeparator}clash';
  }

  String _resolveDefaultCoreBin() {
    if (cli.coreBin != null) return cli.coreBin!;
    if (isAndroid) return 'libclash.so';
    final exeDir = File(Platform.resolvedExecutable).parent.path;
    final binName = isWindows ? 'mihomo.exe' : 'mihomo';
    return '$exeDir${Platform.pathSeparator}native${Platform.pathSeparator}$binName';
  }

  Future<void> initialize({
    bool startInTray = false,
    Future<void>? windowReady,
  }) async {
    if (_initialized) return;
    _hidden = startInTray;
    _bootError = '';

    shell.attachCallbacks(
      PlatformWindowCallbacks(
        onShowWindow: restoreFromTray,
        onToggleWindow: () {
          if (_hidden) {
            unawaited(restoreFromTray());
          } else {
            unawaited(shell.hideWindow().then((_) => onMinimizeToTray()));
          }
        },
        onCloseWindow: handleCloseButton,
        onMinimizeWindow: onMinimizeToTray,
        onTrayRightClick: () async {
          await refreshTrayMenu();
          await shell.popUpTrayMenu();
        },
        onTrayMenuClick: _handleTrayMenuClick,
      ),
    );

    try {
      final homeDir = await _resolveDefaultHomeDir();
      final legacyDir = await _resolveDefaultLegacyDir();
      final coreBin = _resolveDefaultCoreBin();
      final platformMode = isAndroid ? 'android' : 'desktop';

      if (!core.isOpen) {
        try {
          await core.open(
            homeDir: homeDir,
            legacyDir: legacyDir,
            coreBin: coreBin,
            platformMode: platformMode,
          );
        } catch (e) {
          // On Android the VPN service can still hold the data-directory
          // lock when it auto-rebinds ahead of the UI engine (overlay
          // reinstall with a persisted "VPN connected" state). Stopping our
          // own service releases the lock; retry once before giving up.
          if (isAndroid && e.toString().contains('already in use')) {
            await vpn.stopVpn();
            await Future<void>.delayed(const Duration(milliseconds: 400));
            await core.open(
              homeDir: homeDir,
              legacyDir: legacyDir,
              coreBin: coreBin,
              platformMode: platformMode,
            );
          } else {
            rethrow;
          }
        }
      }

      _eventSub?.cancel();
      _eventSub = core.events.listen((evt) {
        if (_disposed || _exiting) return;
        if (evt['event'] == 'geo-progress') {
          _geoProgress = (evt['value'] as num?)?.toInt();
          notifyListeners();
        }
      });

      if (isAndroid) {
        await _rebindAndroidVpn();
      }

      final initial = await Future.wait<dynamic>([
        syncState(),
        if (isAndroid)
          Future<dynamic>.value(false)
        else
          core.proxyStatus().catchError((_) => false),
      ]);
      _systemProxy = initial[1] == true || initial[1] == 'true';

      _initialized = true;
      try {
        final schema = await core.preferencesSchema();
        if (!_disposed && !_exiting) {
          _schema = schema;
        }
      } catch (_) {
        // Schema failure only hides shortcut bindings; the app still boots.
      }
      _startPollTimer();
      if (isVisible) {
        unawaited(poll().catchError((_) {}));
      }
      if (shell.isDesktop) {
        unawaited(setupTray().catchError((_) {}));
        // Schema is already loaded above, so shortcut registration cannot race it.
        unawaited(configureShortcuts().catchError((_) {}));
        if (settings['hideAfterStartup'] == true &&
            settings['hideTrayIcon'] != true) {
          if (windowReady != null) await windowReady;
          _hidden = true;
          await shell.hideWindow();
        }
      }
      notifyListeners();
    } catch (e) {
      _bootError = e.toString();
      if (_hidden && shell.isDesktop && !_exiting) {
        _hidden = false;
        await shell.showWindow();
      }
      notifyListeners();
    }
  }

  Future<void> _rebindAndroidVpn() async {
    if (!vpn.isSupported) return;
    try {
      final snap = await vpn.getVpnState();
      _vpnActive = snap.active;
      if (snap.active) {
        await core.androidVpnState(
          active: snap.active,
          controllerEndpoint: snap.controllerEndpoint,
          coreSecret: snap.coreSecret,
          startedAt: snap.startedAt,
        );
      }
    } catch (_) {}
  }

  Timer? _hiddenRefreshTimer;

  void _startPollTimer() {
    _pollTimer?.cancel();
    _pollTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (isVisible || (shell.isDesktop && !_exiting)) {
        unawaited(poll().catchError((_) {}));
      }
    });
    _hiddenRefreshTimer?.cancel();
    _hiddenRefreshTimer = Timer.periodic(const Duration(seconds: 60), (_) {
      if (isVisible || _exiting) return;
      unawaited(core.state().catchError((_) => <String, dynamic>{}));
    });
  }

  void setAppPaused(bool paused) {
    if (_appPaused == paused) return;
    _appPaused = paused;
    if (paused) {
      if (isAndroid) {
        PaintingBinding.instance.imageCache.clear();
        unawaited(core.trimMemory().catchError((_) {}));
      }
    } else {
      if (isAndroid) {
        unawaited(
          _rebindAndroidVpn()
              .then((_) => syncState())
              .catchError((Object _) {}),
        );
      }
      if (isVisible) {
        unawaited(poll().catchError((_) {}));
      }
    }
    notifyListeners();
  }

  Future<void> onMinimizeToTray() async {
    _hidden = true;
    // Soft-Trim: flush Skia/Flutter image cache, drop transient view models, trim Rust & OS working set
    PaintingBinding.instance.imageCache.clear();
    _groups = {};
    _connections = {};
    _logs = [];
    _previousLogBatch = null;
    _rules = [];
    _ruleProviders = {};
    await core.trimMemory();
    notifyListeners();
  }

  Future<void> restoreFromTray() async {
    if (_exiting) return;
    _hidden = false;
    if (shell.isDesktop) {
      await shell.showWindow();
    }
    notifyListeners();
    await syncState();
    await _refreshActiveViewData();
    await poll();
  }

  Future<void> handleCloseButton() async {
    if (!shell.isDesktop) return;
    if (settings['hideTrayIcon'] == true) {
      await shell.minimizeWindow();
      await onMinimizeToTray();
    } else {
      await shell.hideWindow();
      await onMinimizeToTray();
    }
  }

  Future<void> togglePin() async {
    if (!shell.isDesktop) return;
    _pinned = !_pinned;
    await shell.setAlwaysOnTop(_pinned);
    notifyListeners();
  }

  Future<void> toggleMaximize() async {
    if (!shell.isDesktop) return;
    _maximized = await shell.toggleMaximize();
    notifyListeners();
  }

  void clearToast() {
    if (_statusToast.isNotEmpty) {
      _statusToast = '';
    }
  }

  void notify(String msg) {
    _statusToast = msg;
    notifyListeners();
  }

  /// Maps core-channel failures to a user-facing message; everything else
  /// (local validation errors, subscription errors) keeps its original text.
  String _friendlyError(Object e) {
    final raw = e is CoreRpcException ? e.message : e.toString();
    if (isLinux && !isAndroid) {
      final linux = friendlyLinuxServiceError(raw, zh: zh);
      if (linux != null) return linux;
    }
    if (e is CoreRpcException) {
      final trimmed = raw.trim();
      if (trimmed.isNotEmpty &&
          trimmed.toLowerCase() != 'engine unreachable' &&
          !trimmed.toLowerCase().contains('timed out waiting for core')) {
        return trimmed;
      }
      return tr('The core is not responding.', '内核未响应。');
    }
    return raw;
  }

  void setProxyDensity(String density) {
    final next = density == 'comfortable' ? 'comfortable' : 'compact';
    if (_proxyDensity == next) return;
    _proxyDensity = next;
    notifyListeners();
  }

  void _setAlert(AppAlert alert) {
    _alert = alert;
    notifyListeners();
    if (shell.isDesktop && _initialized && settings['hideTrayIcon'] != true) {
      unawaited(refreshTrayIcon().catchError((_) {}));
    }
  }

  void dismissAlert() {
    if (_alert == null) return;
    _alert = null;
    notifyListeners();
    if (shell.isDesktop && _initialized && settings['hideTrayIcon'] != true) {
      unawaited(refreshTrayIcon().catchError((_) {}));
    }
  }

  Future<void> retryAlert() async {
    final alert = activeAlert;
    if (alert == null) return;
    switch (alert.code) {
      case 'core':
        if (connected) {
          dismissAlert();
        } else {
          await restartCore();
        }
      case 'port':
        dismissAlert();
        await setSystemProxy(true);
      case 'subscription':
        final url = _lastDownloadUrl;
        dismissAlert();
        if (url.isNotEmpty) {
          await downloadProfile(url);
        } else if (activeProfileId != null) {
          await refreshProfile(activeProfileId!);
        }
      case 'tun':
        dismissAlert();
        await selectPage(AppPage.general);
      default:
        dismissAlert();
        await poll();
    }
  }

  static final _diagUrlUserRe = RegExp(r'(https?://)[^/@\s]+@');
  static final _diagUrlQueryRe = RegExp(r'(https?://[^\s?#]+)\?[^\s#]*');
  static final _diagSecretRe = RegExp(
    r'\b(secret|token|password|license_key|authorization)=([^&\s;"'
    "'"
    r']+)',
    caseSensitive: false,
  );

  String _scrubDiag(String s) {
    if (s.isEmpty) return s;
    final home =
        Platform.environment['USERPROFILE'] ?? Platform.environment['HOME'] ?? '';
    var out = s;
    if (home.isNotEmpty) {
      out = out.replaceAll(home, '~');
      final slashed = home.replaceAll(r'\', '/');
      if (slashed != home) out = out.replaceAll(slashed, '~');
    }
    out = out.replaceAllMapped(_diagUrlUserRe, (m) => '${m[1]}[REDACTED]@');
    out = out.replaceAllMapped(_diagUrlQueryRe, (m) => '${m[1]}?[REDACTED]');
    out = out.replaceAllMapped(_diagSecretRe, (m) => '${m[1]}=[REDACTED]');
    return out;
  }

  Map<String, dynamic> _redactSettings(Map<String, dynamic> src) {
    const sensitive = {
      'coresecret',
      'secret',
      'token',
      'password',
      'authorization',
      'trayscriptpath',
    };
    final out = <String, dynamic>{};
    for (final entry in src.entries) {
      final k = entry.key.toLowerCase();
      if (sensitive.any((s) => k.contains(s))) {
        out[entry.key] = '[REDACTED]';
      } else if (entry.value is Map) {
        out[entry.key] = _redactSettings(
          Map<String, dynamic>.from(entry.value as Map),
        );
      } else if (entry.value is String) {
        out[entry.key] = _scrubDiag(entry.value as String);
      } else {
        out[entry.key] = entry.value;
      }
    }
    return out;
  }

  Future<String> exportDiagnostics() async {
    final nowDt = _now();
    String two(int n) => n.toString().padLeft(2, '0');
    final stamp =
        '${nowDt.year}${two(nowDt.month)}${two(nowDt.day)}-${two(nowDt.hour)}${two(nowDt.minute)}${two(nowDt.second)}';
    List<String> recentLogs = const [];
    try {
      if (core.isOpen) {
        final raw = await core.logs(cursor: 0);
        final lines = raw
            .join('\n')
            .split('\n')
            .where((l) => l.isNotEmpty)
            .toList();
        recentLogs = lines
            .skip((lines.length - 200).clamp(0, lines.length))
            .map(_scrubDiag)
            .toList();
      }
    } catch (_) {}

    final alert = activeAlert;
    final buf = StringBuffer()
      ..writeln('ModernSparkle Diagnostics')
      ..writeln('Generated: ${nowDt.toIso8601String()}')
      ..writeln('Platform: ${Platform.operatingSystem} ${Platform.operatingSystemVersion}')
      ..writeln('Connected: $connected')
      ..writeln('ServiceHealthy: $_serviceHealthy')
      ..writeln('SystemProxy: $_systemProxy')
      ..writeln('VPN Active: $_vpnActive')
      ..writeln('Mode: ${settings['mode'] ?? 'rule'}')
      ..writeln('TUN Enabled: ${settings['tun']?['enable'] == true}')
      ..writeln('Core Version: $coreVersion')
      ..writeln('Active Alert: ${alert == null ? 'none' : '${alert.code}: ${_scrubDiag(alert.summary)}'}')
      ..writeln('')
      ..writeln('--- Settings (redacted) ---')
      ..writeln(const JsonEncoder.withIndent('  ').convert(_redactSettings(settings)))
      ..writeln('')
      ..writeln('--- Recent Logs (${recentLogs.length} lines) ---')
      ..writeln(recentLogs.join('\n'));

    final homeDir = (_state['home'] ?? await _resolveDefaultHomeDir()).toString();
    final logsDir = Directory('$homeDir${Platform.pathSeparator}logs');
    if (!logsDir.existsSync()) logsDir.createSync(recursive: true);
    final fileName = 'diagnostics-$stamp.txt';
    final outFile = File('${logsDir.path}${Platform.pathSeparator}$fileName');
    await outFile.writeAsString(buf.toString());
    if (shell.isDesktop) {
      try {
        await core.openLogs();
      } catch (_) {}
    }
    notify(tr('Diagnostics exported: $fileName', '诊断包已导出：$fileName'));
    return outFile.path;
  }

  Future<void> syncState() async {
    final prevConnected = connected;
    final prevMode = settings['mode'];
    final prevTun = settings['tun']?['enable'] == true;
    final data = await core.state();
    var svcOk = false;
    if (!isAndroid && data['settings']?['serviceMode'] == true) {
      try {
        svcOk = await core.serviceStatus();
      } catch (_) {}
    }
    _serviceHealthy = svcOk;
    try {
      final scRaw = data['subconverter'] is Map
          ? data['subconverter'] as Map
          : await core.subconverterStatus();
      final sc = Map<String, dynamic>.from(scRaw);
      _subconverterRunning = sc['running'] == true;
      _subconverterAvailable = sc['available'] == true;
      _subconverterUrl = (sc['url'] ?? '').toString();
    } catch (_) {}

    if (_page == AppPage.profiles) {
      try {
        _profileTimes = await core.profileTimes();
      } catch (_) {}
    }
    _state = data;
    if (connected && _alert?.code == 'core') {
      _alert = null;
    }
    _connSort = (data['settings']?['connectionOrder'] as String?) ?? 'Time';
    notifyListeners();
    final nextMode = settings['mode'];
    final nextTun = settings['tun']?['enable'] == true;
    if (shell.isDesktop &&
        _initialized &&
        settings['hideTrayIcon'] != true &&
        (prevConnected != connected ||
            prevMode != nextMode ||
            prevTun != nextTun)) {
      unawaited(refreshTrayIcon().catchError((_) {}));
    }
  }

  Future<void> selectPage(AppPage next) async {
    if (_sortingMenu || _page == next) return;
    _page = next;
    if (next == AppPage.logs) {
      _previousLogBatch = null;
      _logCursor = 0;
    }
    _connPaused = false;
    notifyListeners();
    await _refreshActiveViewData();
    if (isVisible) {
      await poll();
    }
  }

  Future<void> _refreshActiveViewData() async {
    if (!core.isOpen || _exiting) return;
    try {
      if (_page == AppPage.proxies) {
        final res = await core.proxies();
        _groups = Map<String, dynamic>.from(res['proxies'] as Map? ?? const {});
      } else if (_page == AppPage.profiles) {
        _profileTimes = await core.profileTimes();
      } else if (_page == AppPage.rules) {
        await refreshRulesAndProviders();
      }
      notifyListeners();
    } catch (_) {}
  }

  Future<void> refreshRulesAndProviders() async {
    final results = await Future.wait<dynamic>([
      core.rules().catchError((_) => const <String, dynamic>{'rules': []}),
      core.ruleProviders().catchError(
        (_) => const <String, dynamic>{'providers': {}},
      ),
    ]);
    final rulesMap = Map<String, dynamic>.from(results[0] as Map? ?? const {});
    final rpMap = Map<String, dynamic>.from(results[1] as Map? ?? const {});
    _rules = (rulesMap['rules'] as List? ?? const [])
        .map((e) => Map<String, dynamic>.from(e as Map))
        .toList();
    final providersRaw = (rpMap['providers'] as Map?) ?? const {};
    _ruleProviders = {
      for (final entry in providersRaw.entries)
        entry.key.toString(): Map<String, dynamic>.from(entry.value as Map),
    };
    notifyListeners();
  }

  Future<void> poll() async {
    if (_polling || _busy || _exiting || _state.isEmpty) {
      return;
    }
    // TUN start-failure latch must run even in the tray (Logs page is not visible).
    if (!isVisible) {
      _polling = true;
      try {
        if (isLinux && !isAndroid && settings['tun']?['enable'] == true) {
          final rawLogs = await core.logs(cursor: _logCursor);
          final batch = rawLogs
              .join('\n')
              .split('\n')
              .where((s) => s.isNotEmpty)
              .toList();
          _checkRuntimeTunFailure(batch);
          _logCursor += rawLogs.length;
        } else if (shell.isDesktop && isWindows && settings['hideTrayIcon'] != true) {
          if (connected) {
            final cs = await core.trafficTotals();
            final nowDt = _now();
            final now = nowDt.millisecondsSinceEpoch;
            final u = (cs['uploadTotal'] as num?)?.toInt() ?? 0;
            final d = (cs['downloadTotal'] as num?)?.toInt() ?? 0;
            if (_prevTimeMs != 0 && now > _prevTimeMs) {
              _up = ((u - _prevUp).clamp(0, 1 << 54) * 1000 / (now - _prevTimeMs))
                  .round();
              _down =
                  ((d - _prevDown).clamp(0, 1 << 54) * 1000 / (now - _prevTimeMs))
                      .round();
            }
            _prevTimeMs = now;
            _prevUp = u;
            _prevDown = d;
          }
          await refreshTrayIcon();
        }
      } catch (_) {
      } finally {
        _polling = false;
      }
      return;
    }
    _polling = true;
    _pollCount++;
    try {
      if (!connected) {
        _up = 0;
        _down = 0;
        _prevTimeMs = 0;
        rates.value = (0, 0, _now().difference(startedAt).inSeconds);
        await syncState();
        if (shell.isDesktop &&
            isWindows &&
            settings['hideTrayIcon'] != true &&
            enhancedTray.contains('speed')) {
          await refreshTrayIcon();
        }
        return;
      }
      final currentPage = _page;
      final onConnections = currentPage == AppPage.connections;
      final cs = onConnections
          ? await core.connectionList(
              text: _connSearch,
              key: _connSort,
              offset: _connOffset,
              limit: maxConnectionPageRows,
              frozen: _connPaused,
              reverse: settings['connectionReverse'] == true,
            )
          : await core.trafficTotals();
      if (_exiting || _disposed) return;

      final nowDt = _now();
      final now = nowDt.millisecondsSinceEpoch;
      final u = (cs['uploadTotal'] as num?)?.toInt() ?? 0;
      final d = (cs['downloadTotal'] as num?)?.toInt() ?? 0;
      if (_prevTimeMs != 0 && now > _prevTimeMs) {
        _up = ((u - _prevUp).clamp(0, 1 << 54) * 1000 / (now - _prevTimeMs))
            .round();
        _down = ((d - _prevDown).clamp(0, 1 << 54) * 1000 / (now - _prevTimeMs))
            .round();
      }
      _prevTimeMs = now;
      _prevUp = u;
      _prevDown = d;
      rates.value = (_up, _down, nowDt.difference(startedAt).inSeconds);

      var shouldNotify = false;
      if (onConnections && _page == AppPage.connections) {
        _connections = cs;
        shouldNotify = true;
      }

      if (_page == AppPage.logs && !_logsStopped) {
        final prevLen = _logs.length;
        final rawLogs = await core.logs(cursor: _logCursor);
        final batch = rawLogs
            .join('\n')
            .split('\n')
            .where((s) => s.isNotEmpty)
            .toList();
        if (_page == AppPage.logs && !_logsStopped) {
          _receiveLogs(batch);
          if (_logs.length != prevLen || batch.isNotEmpty) {
            shouldNotify = true;
          }
        }
      } else if (isLinux &&
          !isAndroid &&
          settings['tun']?['enable'] == true) {
        final rawLogs = await core.logs(cursor: _logCursor);
        final batch = rawLogs
            .join('\n')
            .split('\n')
            .where((s) => s.isNotEmpty)
            .toList();
        _checkRuntimeTunFailure(batch);
        _logCursor += rawLogs.length;
      }

      if (_state['connected'] != true ||
          (_page == AppPage.general && now ~/ 1000 % 5 == 0)) {
        await syncState();
        shouldNotify = false;
      }

      if (shell.isDesktop &&
          isWindows &&
          settings['hideTrayIcon'] != true &&
          enhancedTray.contains('speed')) {
        await refreshTrayIcon();
      }

      if (shouldNotify) {
        notifyListeners();
      }
    } catch (e) {
      if (!_exiting && !_disposed) {
        _state = {..._state, 'connected': false, 'error': _friendlyError(e)};
        notifyListeners();
      }
    } finally {
      _polling = false;
    }
  }

  void _receiveLogs(List<String> next) {
    final prev = _previousLogBatch;
    if (prev == null) {
      final preload = (settings['logPreloadLineCount'] as num? ?? 30)
          .toInt()
          .clamp(0, maxUiLogRows);
      _logs = next.skip((next.length - preload).clamp(0, next.length)).toList();
    } else {
      var start = 0;
      while (start < prev.length) {
        final common = prev.length - start;
        if (common <= next.length &&
            prev[start] == next.firstOrNull &&
            Iterable<int>.generate(common)
                .every((i) => prev[start + i] == next[i])) {
          break;
        }
        start++;
      }
      final added = next.skip(prev.length - start).toList();
      _logs.addAll(added);
      if (_logs.length > maxUiLogRows) {
        _logs.removeRange(0, _logs.length - maxUiLogRows);
      }
      _checkRuntimeTunFailure(added);
    }
    _previousLogBatch = next;
    _logCursor += next.length;
  }

  bool _revertingTun = false;
  int _tunWatchGen = 0;

  void _cancelTunFailureWatch() {
    _tunWatchGen++;
  }

  void _armTunFailureWatch() {
    _cancelTunFailureWatch();
    if (isAndroid || settings['tun']?['enable'] != true) return;
    if (!isLinux && !isWindows) return;
    final gen = _tunWatchGen;
    Future<void>.delayed(const Duration(seconds: 8), () async {
      if (gen != _tunWatchGen ||
          _exiting ||
          settings['tun']?['enable'] != true) {
        return;
      }
      try {
        final rawLogs = await core.logs(cursor: _logCursor);
        final batch = rawLogs
            .join('\n')
            .split('\n')
            .where((s) => s.isNotEmpty)
            .toList();
        _checkRuntimeTunFailure(batch);
      } catch (_) {}
    });
  }

  void _checkRuntimeTunFailure(List<String> addedLines) {
    if (isAndroid || _revertingTun) return;
    if (settings['tun']?['enable'] != true) return;
    if (!isLinux && !isWindows) return;
    for (final line in addedLines) {
      if (isTunStartFailureLog(line, windows: isWindows)) {
        _revertingTun = true;
        unawaited(_revertFailedTun(line));
        break;
      }
    }
  }

  Future<void> _revertFailedTun(String rawError) async {
    _cancelTunFailureWatch();
    try {
      await core.setting(
        key: 'tun',
        value: {...?settings['tun'] as Json?, 'enable': false},
      );
      await syncState();
    } catch (_) {
    } finally {
      _revertingTun = false;
      final friendly = _friendlyError(rawError);
      _setAlert(
        AppAlert(
          code: 'tun',
          summary: tr(
            'TUN failed to start and was reverted.',
            'TUN 启动失败，已自动关闭。',
          ),
          detail: friendly,
          timestamp: _now(),
        ),
      );
      notify(friendly);
    }
  }

  Future<T?> operate<T>(Future<T> Function() action) async {
    if (_busy) return null;
    _busy = true;
    notifyListeners();
    try {
      final result = await action();
      await syncState();
      return result;
    } catch (e) {
      notify(_friendlyError(e));
      return null;
    } finally {
      _busy = false;
      notifyListeners();
      if (isVisible) {
        unawaited(poll().catchError((_) {}));
      }
    }
  }

  Future<void> setSetting(String key, dynamic val) => operate(() async {
    if (key == 'tun') {
      _cancelTunFailureWatch();
    }
    await core.setting(key: key, value: val);
    await syncState();
    if (key == 'tun') {
      if (settings['tun']?['enable'] == true) {
        _armTunFailureWatch();
      } else {
        _cancelTunFailureWatch();
      }
    }
    if (_page == AppPage.proxies) {
      await _refreshActiveViewData();
    }
    if (shell.isDesktop) {
      if (key.startsWith('shortcut')) await configureShortcuts();
      if (key == 'language' ||
          key == 'mode' ||
          key.contains('Tray') ||
          key.startsWith('tray') ||
          key.startsWith('icon') ||
          key == 'useModeIcons' ||
          key == 'systemProxy') {
        await setupTray();
      }
    }
  });

  Future<void> setSystemProxy(bool on) => operate(() async {
    try {
      if (on) {
        await core.proxyOn();
      } else {
        await core.proxyOff();
      }
      final status = await core.proxyStatus();
      _systemProxy = status == true || status == 'true';
      if (_alert?.code == 'port') _alert = null;
      if (shell.isDesktop && settings['hideTrayIcon'] != true) {
        await refreshTrayIcon();
      }
    } catch (e) {
      if (on) {
        final msg = _friendlyError(e);
        _setAlert(
          AppAlert(
            code: 'port',
            summary: tr(
              'Failed to enable system proxy.',
              '开启系统代理失败。',
            ),
            detail: msg,
            timestamp: _now(),
          ),
        );
      }
      rethrow;
    }
  });

  /// Merge local-only subscriptions into the shared `~/.config/clash` catalog,
  /// back up the current copy and link to it.
  Future<void> linkDefaultProfiles() => operate(() async {
    await core.linkDefaultProfiles();
  });

  /// Remember that the one-time merge-and-link prompt was declined.
  Future<void> dismissProfilesLink() => operate(() async {
    await core.dismissProfilesLink();
  });

  Future<void> toggleAndroidVpn() async {
    if (!vpn.isSupported) return;
    await operate(() async {
      if (_vpnActive) {
        await vpn.stopVpn();
        _vpnActive = false;
        await _syncInactiveVpnState();
      } else {
        await _connectAndroidVpn();
      }
    });
  }

  Future<void> _connectAndroidVpn({String? coreSecret}) async {
    final ok = await vpn.requestVpnPermission();
    if (ok == null) return;
    if (!ok) {
      throw StateError(tr('VPN permission was denied', '未授予 VPN 权限'));
    }
    final dns = await vpn.getSystemDns();
    final renderedMap = await core.androidRenderRuntime(dnsServers: dns);
    final yaml = (renderedMap['yaml'] ?? '').toString();
    final homeDir = (_state['home'] ?? await _resolveDefaultHomeDir())
        .toString();
    // Android memory-limit contract: 0 = unlimited, negative = the
    // platform default (36 MiB in ClashVpnService). A missing preference
    // delegates the default to the native layer via -1; never substitute
    // 0 here, because 0 means UNLIMITED on the Kotlin side.
    final memLimit = (settings['coreMemLimitMb'] as num?)?.toInt() ?? -1;
    final secret =
        (coreSecret ??
                renderedMap['coreSecret'] ??
                settings['coreSecret'] ??
                '')
            .toString();
    final snap = await vpn.startVpn(
      runtimeYaml: yaml,
      homeDir: homeDir,
      memLimitMb: memLimit,
      dnsServers: dns,
      coreSecret: secret.isEmpty ? null : secret,
      accessMode: (settings['androidAccessMode'] ?? '').toString(),
      accessPackages:
          (settings['androidAccessPackages'] as List?)
              ?.map((e) => e.toString())
              .toList() ??
          const [],
      allowIpv6: settings['ipv6'] == true,
      bypassPrivateNetwork: settings['androidBypassPrivateNetwork'] == true,
      allowBypass: settings['androidAllowBypass'] == true,
      systemProxy: settings['androidSystemProxy'] == true,
      mixedPort: (settings['mixed-port'] as num?)?.toInt() ?? 7890,
    );
    _vpnActive = snap.active;
    await core.androidVpnState(
      active: snap.active,
      controllerEndpoint: snap.controllerEndpoint,
      coreSecret: snap.coreSecret,
      startedAt: snap.startedAt,
    );
  }

  Future<void> _syncInactiveVpnState() => core.androidVpnState(
    active: false,
    controllerEndpoint: '',
    coreSecret: '',
    startedAt: 0,
  );

  /// Per-app VPN access control (ClashMeta for Android semantics).
  /// `mode` is '' (off), 'allow' (only listed apps use the tunnel) or
  /// 'block' (listed apps bypass the tunnel). A live tunnel restarts so the
  /// new list takes effect immediately, mirroring renewCoreSecret. The
  /// settings RPCs are issued directly because [operate] is not reentrant
  /// (setSetting would be swallowed by the busy guard).
  Future<bool> setAndroidAccessControl(
    String mode,
    List<String> packages,
  ) async {
    final result = await operate(() async {
      await core.setting(key: 'androidAccessMode', value: mode);
      await core.setting(key: 'androidAccessPackages', value: packages);
      await syncState();
      if (isAndroid && _vpnActive) {
        await vpn.stopVpn();
        _vpnActive = false;
        await _syncInactiveVpnState();
        await _connectAndroidVpn();
      }
      return true;
    });
    return result == true;
  }

  Future<List<Map<String, String>>> listInstalledApps() =>
      vpn.getInstalledApps();

  /// Create a backup archive (settings + subscription catalog + profiles)
  /// and return its path. Optionally encrypt with an `age` [passphrase]
  /// (`scrypt`) or [recipient] (`age1pq1...` / `age1...`). The archive format
  /// is identical across desktop and Android, so any build restores any backup.
  Future<String> backupExport({String? passphrase, String? recipient}) async {
    final path = await operate(() async {
      final res = await core.backupExport(
        passphrase: passphrase,
        recipient: recipient,
      );
      return (res['path'] ?? '').toString();
    });
    return path ?? '';
  }

  /// Generate a fresh age recipient key pair in the core. The secret key is
  /// returned to the caller only and is never persisted or logged; the UI must
  /// drop its reference as soon as the dialog closes or changes mode.
  Future<({String publicKey, String secretKey})?> generateAgeKeypair() async {
    final res = await operate(() async {
      final r = await core.backupKeygen();
      return (
        publicKey: (r['public_key'] ?? '').toString(),
        secretKey: (r['secret_key'] ?? '').toString(),
      );
    });
    if (res == null || res.publicKey.isEmpty || res.secretKey.isEmpty) {
      return null;
    }
    return res;
  }

  /// Save a one-time private key to a user-chosen `.txt` file. Returns the
  /// written path, or `null` when the user cancels or saving is unsupported.
  Future<String?> savePrivateKeyFile(String secretKey) => shell.saveTextFile(
    suggestedName: 'age-private-key.txt',
    content: '$secretKey\n',
  );

  /// Restore from a backup archive (same cross-platform zip or `.zip.age`
  /// format) and re-sync dashboard state afterwards.
  Future<void> backupImport(
    String path, {
    String? passphrase,
    String? identity,
  }) => operate(() async {
    await core.backupImport(
      path: path,
      passphrase: passphrase,
      identity: identity,
    );
    await syncState();
  });

  /// Set one of the Android VPN-builder settings and restart a live tunnel
  /// so the change applies immediately (CMFA reconnects on network settings
  /// changes too). Operate-safe: issues the settings RPC directly.
  Future<bool> setAndroidNetworkSetting(String key, bool value) async {
    final result = await operate(() async {
      await core.setting(key: key, value: value);
      await syncState();
      if (isAndroid && _vpnActive) {
        await vpn.stopVpn();
        _vpnActive = false;
        await _syncInactiveVpnState();
        await _connectAndroidVpn();
      }
      return true;
    });
    return result == true;
  }

  /// Rotate the controller secret. On Android the JNI core keeps the secret
  /// it was started with, so a live VPN is restarted with the new value.
  /// Returns false when [operate] swallows an error.
  Future<bool> renewCoreSecret() async {
    final result = await operate(() async {
      final renewed = await core.renewSecret();
      if (isAndroid && _vpnActive) {
        await vpn.stopVpn();
        _vpnActive = false;
        await _syncInactiveVpnState();
        await _connectAndroidVpn(coreSecret: renewed);
      }
      return true;
    });
    return result == true;
  }

  Future<void> selectProfile(String id) => operate(() async {
    await core.select(id: id);
    await syncState();
    if (_page == AppPage.proxies) {
      final res = await core.proxies();
      _groups = Map<String, dynamic>.from(res['proxies'] as Map? ?? const {});
    }
  });

  Future<void> selectProxy(String group, String choice) => operate(() async {
    await core.choice(group: group, choice: choice);
    final res = await core.proxies();
    _groups = Map<String, dynamic>.from(res['proxies'] as Map? ?? const {});
  });

  Future<void> testNodeDelay(String name) async {
    testingNodes.add(name);
    notifyListeners();
    try {
      await core.delay(name: name);
      final res = await core.proxies();
      _groups = Map<String, dynamic>.from(res['proxies'] as Map? ?? const {});
    } catch (e) {
      notify(e.toString());
    } finally {
      testingNodes.remove(name);
      notifyListeners();
    }
  }

  Future<void> testGroupDelay(String groupName, List<String> nodeNames) async {
    testingNodes.addAll(nodeNames);
    notifyListeners();
    try {
      await core.groupDelay(name: groupName);
      final res = await core.proxies();
      _groups = Map<String, dynamic>.from(res['proxies'] as Map? ?? const {});
    } catch (e) {
      notify(e.toString());
    } finally {
      testingNodes.removeAll(nodeNames);
      notifyListeners();
    }
  }

  void setProxySearch(String value) {
    _proxySearch = value;
    notifyListeners();
  }

  void toggleProxySearch() {
    _showProxySearch = !_showProxySearch;
    if (!_showProxySearch) _proxySearch = '';
    notifyListeners();
  }

  void toggleGroupCollapsed(String groupName) {
    if (!collapsedGroups.remove(groupName)) {
      collapsedGroups.add(groupName);
    }
    notifyListeners();
  }

  void expandGroup(String groupName) {
    collapsedGroups.remove(groupName);
    notifyListeners();
  }

  void toggleHideTimedOut(String groupName) {
    if (!hideTimeoutGroups.remove(groupName)) {
      hideTimeoutGroups.add(groupName);
    }
    notifyListeners();
  }

  Future<void> downloadProfile(String url) async {
    final trimmed = url.trim();
    if (trimmed.isEmpty) return;
    _lastDownloadUrl = trimmed;
    await _runProfileDownload(() => core.download(url: trimmed));
  }

  Future<void> convertDownloadProfile(
    String url, {
    String target = 'clash',
  }) async {
    final trimmed = url.trim();
    if (trimmed.isEmpty) return;
    _lastDownloadUrl = trimmed;
    final key = target.trim().isEmpty ? 'clash' : target.trim();
    await _runProfileDownload(
      () => core.profilesConvertDownload(url: trimmed, key: key),
    );
  }

  Future<void> _runProfileDownload(Future<Json> Function() fetch) async {
    if (_busy) return;
    _downloadResetTimer?.cancel();
    _busy = true;
    _downloadButtonState = 'loading';
    notifyListeners();
    try {
      await fetch();
      await syncState();
      _profileTimes = await core.profileTimes();
      _downloadButtonState = 'success';
      if (_alert?.code == 'subscription') _alert = null;
    } catch (e) {
      _downloadButtonState = 'error';
      final msg = _friendlyError(e);
      _setAlert(
        AppAlert(
          code: 'subscription',
          summary: tr('Subscription update failed.', '订阅更新失败。'),
          detail: msg,
          timestamp: _now(),
        ),
      );
      notify(msg);
    } finally {
      _busy = false;
      notifyListeners();
      _downloadResetTimer = Timer(const Duration(seconds: 3), () {
        if (!_disposed) {
          _downloadButtonState = 'idle';
          notifyListeners();
        }
      });
    }
  }

  Future<void> refreshProfile(String id) => operate(() async {
    refreshingProfiles.add(id);
    notifyListeners();
    try {
      await core.refresh(id: id);
      _profileTimes = await core.profileTimes();
    } finally {
      refreshingProfiles.remove(id);
      notifyListeners();
    }
  });

  Future<void> refreshAllProfiles() => operate(() async {
    for (final f in files) {
      final url = (f['url'] ?? '').toString();
      if (url.isEmpty) continue;
      final pid = (f['time'] ?? '').toString();
      refreshingProfiles.add(pid);
      notifyListeners();
      try {
        await core.refresh(id: pid);
      } finally {
        refreshingProfiles.remove(pid);
        notifyListeners();
      }
    }
    _profileTimes = await core.profileTimes();
  });

  Future<void> importProfilePaths(List<String> paths) => operate(() async {
    for (final path in paths) {
      await core.importProfile(path: path);
    }
    _profileTimes = await core.profileTimes();
  });

  Future<void> openProfileSectionsEditor(
    String id, {
    required bool rulesView,
  }) async {
    try {
      final model = await core.profileModel(id: id);
      _editingProfileId = id;
      _editingRules = rulesView;
      _editorModel = model;
      _page = AppPage.profiles;
      notifyListeners();
    } catch (e) {
      notify(e.toString());
    }
  }

  void closeProfileEditor() {
    _editorModel = null;
    notifyListeners();
  }

  /// Reloads the running config from the given profile's files, but only when
  /// it is the active profile. Raw RPC with no busy handling — call inside
  /// [operate] or via [refreshProfileIfActive].
  ///
  /// Rationale: the core contract (PLAN §4.3) is that profile text edits
  /// (`edit`, `profile-model-save`, `profile-section`, `profile-add-rule`)
  /// persist files without re-applying runtime.yaml; the running config only
  /// reloads on select/download/refresh. Refreshing here keeps the user's
  /// "I saved, it applies" expectation without violating that contract.
  Future<void> refreshActiveProfile(String id) async {
    if (id.isEmpty || id != activeProfileId) return;
    await core.select(id: id);
    _profileTimes = await core.profileTimes();
    await syncState();
  }

  /// [refreshActiveProfile] wrapped in [operate], for callers outside a busy
  /// cycle. No-op unless [id] is the active profile.
  Future<void> refreshProfileIfActive(String id) async {
    if (id.isEmpty || id != activeProfileId) return;
    await operate(() => refreshActiveProfile(id));
  }

  Future<void> saveProfileEditor(Json changes) async {
    final id = _editingProfileId;
    await core.profileModelSave(
      id: id,
      text: _editorModel?['revision']?.toString(),
      value: changes,
    );
    _editorModel = null;
    await syncState();
    notifyListeners();
    // The save only wrote profile files; reload the running config when the
    // edited profile is the one in use.
    await refreshProfileIfActive(id);
  }

  Future<void> addQuickRule(String rule) async {
    final id = activeProfileId;
    if (id == null || id.isEmpty) {
      notify(tr('Select a profile first', '请先选择一个配置文件'));
      return;
    }
    var added = false;
    await operate(() async {
      final res = await core.profileAddRule(id: id, text: rule);
      added = res['added'] == true;
      if (added) {
        notify('${tr('Rule added', '已添加规则')}: $rule');
      } else {
        notify('${tr('Rule already exists', '规则已存在')}: $rule');
      }
    });
    if (added) {
      await refreshProfileIfActive(id);
    }
  }

  void setLogSearch(String v) {
    _logSearch = v;
    notifyListeners();
  }

  void setLogLevelFilter(String level) {
    _logLevelFilter = level;
    notifyListeners();
  }

  void clearLogs() {
    _logs = [];
    notifyListeners();
  }

  void toggleLogsStopped() {
    _logsStopped = !_logsStopped;
    notifyListeners();
    if (!_logsStopped && isVisible) {
      unawaited(poll().catchError((_) {}));
    }
  }

  void setConnectionSearch(String v) {
    _connDebounce?.cancel();
    _connDebounce = Timer(const Duration(milliseconds: 100), () {
      _connSearch = v;
      _connOffset = 0;
      notifyListeners();
      if (isVisible) unawaited(poll().catchError((_) {}));
    });
  }

  void setConnectionPaused(bool paused) {
    _connPaused = paused;
    notifyListeners();
  }

  void setConnectionOffset(int offset) {
    _connOffset = offset;
    if (isVisible) unawaited(poll().catchError((_) {}));
  }

  void setRuleSearch(String v) {
    _ruleSearch = v;
    notifyListeners();
  }

  void setSortingMenu(bool sorting) {
    _sortingMenu = sorting;
    notifyListeners();
  }

  Future<void> resetPreferences() => operate(() async {
    await core.resetPreferences();
    await syncState();
    if (shell.isDesktop) {
      await configureShortcuts();
      await setupTray();
    }
  });

  Future<String> runCoreAction(Future<String> Function() action) async {
    if (_busy) return '';
    _busy = true;
    _coreStatusMessage = '';
    _coreStatusError = false;
    notifyListeners();
    try {
      final msg = await action();
      await syncState();
      _coreStatusMessage = msg;
      _coreStatusError = false;
      return msg;
    } catch (e) {
      _coreStatusMessage = e.toString();
      _coreStatusError = true;
      return _coreStatusMessage;
    } finally {
      _busy = false;
      notifyListeners();
    }
  }

  Future<void> checkCoreUpdates() => runCoreAction(() async {
    final tag = (await core.checkCore()).trim();
    if (tag == coreVersion) {
      _availableCoreTag = null;
      return tr('Up to date', '已是最新版本');
    }
    _availableCoreTag = tag;
    return '${tr('Available', '可用版本')} ($tag)';
  });

  Future<void> installCoreUpdate() => runCoreAction(() async {
    final tag = (await core.updateCore()).trim();
    _availableCoreTag = null;
    return tag.isEmpty ? tr('Core updated', '内核已更新') : 'Mihomo $tag';
  });

  Future<void> rollbackCore() => runCoreAction(() async {
    final tag = (await core.rollbackCore()).trim();
    return tag.isEmpty
        ? tr('Restored previous core', '已回滚到上一版本')
        : 'Mihomo $tag';
  });

  Future<void> validateConfig() => runCoreAction(() async {
    await core.validate();
    return tr('Configuration is valid', '配置校验通过');
  });

  Future<void> restartCore() => runCoreAction(() async {
    await core.restart();
    return tr('Core restarted', '内核已重启');
  });

  Future<void> flushFakeIp() => runCoreAction(() async {
    await core.clearFakeip();
    return tr('FakeIP cache flushed', 'FakeIP 缓存已清空');
  });

  Future<void> flushDns() => runCoreAction(() async {
    await core.clearDns();
    return tr('DNS cache flushed', 'DNS 缓存已清空');
  });

  Future<void> startSubconverter({bool open = true}) => runCoreAction(() async {
    final res = await core.subconverterStart(key: open ? 'open' : '');
    _subconverterRunning = res['running'] == true;
    _subconverterUrl = (res['url'] ?? '').toString();
    return '${tr('Subconverter running at', '本地订阅转换已运行于')} $_subconverterUrl';
  });

  Future<void> stopSubconverter() => runCoreAction(() async {
    await core.subconverterStop();
    _subconverterRunning = false;
    _subconverterUrl = '';
    return tr('Subconverter stopped', '本地订阅转换已停止');
  });

  // Tray & Shortcuts (Desktop only)
  List<String> get enhancedTray => (settings['trayOrders'] ?? '')
      .toString()
      .split(RegExp(r'[, ]+'))
      .where((s) => s.isNotEmpty)
      .toList();

  Future<void> setupTray() async {
    if (!shell.isDesktop) return;
    _trayScriptTimer?.cancel();
    if (settings['hideTrayIcon'] == true) {
      await shell.destroyTray();
      return;
    }
    try {
      await refreshTrayIcon();
      await refreshTrayMenu();
      if (isWindows &&
          enhancedTray.contains('text') &&
          (settings['trayText'] ?? '').toString().isEmpty &&
          (settings['trayScriptPath'] ?? '').toString().isNotEmpty) {
        await runTrayScript();
        final seconds = (settings['trayScriptInterval'] as num? ?? 60).toInt();
        if (seconds > 0) {
          _trayScriptTimer = Timer.periodic(
            Duration(seconds: seconds),
            (_) => unawaited(runTrayScript().catchError((_) {})),
          );
        }
      }
    } catch (_) {}
  }

  Future<void> runTrayScript() async {
    _trayScriptText = await core.trayRun();
    if (shell.isDesktop) await refreshTrayIcon();
  }

  Future<void> refreshTrayIcon() async {
    if (!shell.isDesktop || _exiting || settings['hideTrayIcon'] == true) {
      return;
    }
    final homeDir = (_state['home'] ?? '').toString();
    if (homeDir.isEmpty) return;

    final text = (settings['trayText'] ?? '').toString().isNotEmpty
        ? settings['trayText'].toString()
        : _trayScriptText;
    final parts = enhancedTray
        .where((v) => v != 'text' || text.isNotEmpty)
        .toList();
    if (settings['useModeIcons'] == true) {
      final idx = parts.indexOf('icon');
      if (idx >= 0) parts[idx] = 'mode';
    }
    final rgb =
        int.tryParse(
          (settings['trayColorForeground'] ?? '#000000')
              .toString()
              .replaceFirst('#', ''),
          radix: 16,
        ) ??
        0x000000;

    final hasError = !connected || activeAlert != null;
    final tunActive = settings['tun']?['enable'] == true;
    final modeChar = (settings['mode'] as String? ?? 'rule')
        .substring(0, 1)
        .toUpperCase();
    final Color trayAccent;
    if (hasError) {
      trayAccent = const Color(0xFFD33928);
    } else if (tunActive) {
      trayAccent = const Color(0xFF16A34A);
    } else if (_systemProxy) {
      trayAccent = const Color(0xFF3482FF);
    } else {
      trayAccent = const Color(0xFF6B7280);
    }
    final stateKey =
        '$hasError|$tunActive|$_systemProxy|$modeChar|$text|${enhancedTray.join(',')}';
    final speedChanged = enhancedTray.contains('speed');
    if (!speedChanged && stateKey == _lastTrayStateKey) {
      return;
    }
    _lastTrayStateKey = stateKey;

    final iconPath = await shell.writeGeneratedTrayIcon(
      homeDir: homeDir,
      parts: parts,
      speedText: formatTraffic(_down).split(' ').first,
      modeChar: modeChar,
      customText: text,
      transparent: settings['trayColorTransparent'] == true,
      foreground: Color(0xFF000000 | rgb),
      accent: trayAccent,
      hasError: hasError,
      tunActive: tunActive,
    );
    if (iconPath == null) return;

    final tip = [
      if (text.isNotEmpty) text,
      'ModernSparkle',
      if (hasError)
        tr('Error', '异常')
      else if (tunActive)
        'TUN'
      else if (_systemProxy)
        tr('Proxy', '代理')
      else
        tr('Idle', '空闲'),
      if (enhancedTray.contains('speed'))
        '↑ ${formatTraffic(_up)}/s  ↓ ${formatTraffic(_down)}/s',
    ].join('  ');

    await shell.setTrayIcon(iconPath, tooltip: tip);
  }

  Future<void> refreshTrayMenu() async {
    if (!shell.isDesktop) return;
    final entries = <TrayMenuEntry>[
      TrayMenuEntry(key: 'show', label: tr('Open', '打开')),
      TrayMenuEntry(key: 'proxy', label: tr('Toggle system proxy', '切换系统代理')),
    ];
    if (settings['trayProxiesStyle'] != 'hidden') {
      try {
        final proxiesRes = await core.proxies();
        final proxiesMap = Map<String, dynamic>.from(
          proxiesRes['proxies'] as Map? ?? const {},
        );
        final groupItems = <TrayMenuEntry>[];
        for (final g in proxiesMap.entries) {
          if (g.value is! Map || g.value['type'] != 'Selector') continue;
          final nodes = <TrayMenuEntry>[];
          for (final name in (g.value['all'] as List? ?? const [])) {
            final n = name.toString();
            final hist = proxiesMap[n]?['history'] as List? ?? const [];
            final delay = hist.isEmpty ? null : hist.last['delay'];
            final delayText =
                delay != null && settings['showTrayProxyDelayIndicator'] == true
                ? ' ($delay ms)'
                : '';
            nodes.add(
              TrayMenuEntry(
                key: 'choice:${jsonEncode([g.key, n])}',
                checked: n == g.value['now'],
                label: '$n$delayText',
              ),
            );
          }
          groupItems.add(TrayMenuEntry(label: g.key, submenu: nodes));
        }
        if (groupItems.isNotEmpty) {
          if (settings['trayProxiesStyle'] == 'default') {
            entries.addAll(groupItems);
          } else {
            entries.add(
              TrayMenuEntry(label: tr('Proxies', '代理'), submenu: groupItems),
            );
          }
        }
      } catch (_) {}
    }
    entries.addAll([
      const TrayMenuEntry(isSeparator: true),
      TrayMenuEntry(key: 'exit', label: tr('Quit', '退出')),
    ]);
    await shell.setTrayMenu(entries);
  }

  void _handleTrayMenuClick(String key) {
    if (key.startsWith('choice:')) {
      try {
        final parts = jsonDecode(key.substring(7)) as List;
        if (parts.length >= 2) {
          unawaited(selectProxy(parts[0].toString(), parts[1].toString()));
        }
      } catch (_) {}
    } else if (key == 'proxy') {
      unawaited(setSystemProxy(!_systemProxy));
    } else if (key == 'exit') {
      unawaited(closeNormally());
    } else {
      unawaited(restoreFromTray());
    }
  }

  Future<void> configureShortcuts() async {
    if (!shell.isDesktop) return;
    await shell.unregisterAllHotkeys();
    for (final group in _schema) {
      for (final rawItem in (group['items'] as List? ?? const [])) {
        final item = Map<String, dynamic>.from(rawItem as Map);
        if (item['type'] != 'shortcut') continue;
        final key = item['key'] as String;
        final encoded = settings[key]?.toString();
        if (encoded == null || encoded.isEmpty) continue;
        try {
          await shell.registerHotkey(encoded, () => _invokeShortcut(key));
        } catch (_) {}
      }
    }
  }

  void _invokeShortcut(String key) {
    switch (key) {
      case 'shortcutSystemProxy':
        unawaited(setSystemProxy(!_systemProxy));
      case 'shortcutMixin':
        unawaited(setSetting('mixinEnabled', settings['mixinEnabled'] != true));
      case 'shortcutTun':
        final tunOn = settings['tun']?['enable'] == true;
        if (!tunOn && !_serviceHealthy) {
          notify(
            zh
                ? '启用此模式前，请先安装服务模式。'
                : 'To enable this mode, please install Service Mode first!',
          );
          return;
        }
        unawaited(
          setSetting('tun', {
            ...?settings['tun'] as Json?,
            'enable': !tunOn,
          }),
        );
      case 'shortcutGlobalMode':
        unawaited(setSetting('mode', 'global'));
      case 'shortcutDirectMode':
        unawaited(setSetting('mode', 'direct'));
      case 'shortcutRuleMode':
        unawaited(setSetting('mode', 'rule'));
      case 'shortcutRunTrayScript':
        unawaited(operate(runTrayScript));
      case 'shortcutShowHideDashboard':
        if (_hidden) {
          unawaited(restoreFromTray());
        } else {
          unawaited(shell.hideWindow().then((_) => onMinimizeToTray()));
        }
    }
  }

  Future<void> closeNormally() async {
    if (settings['lightweightMode'] == true && _serviceHealthy) {
      try {
        await core.detachService();
      } catch (_) {}
    }
    await exitClient();
  }

  Future<void> exitClient() async {
    if (_exiting) return;
    _exiting = true;
    _pollTimer?.cancel();
    _hiddenRefreshTimer?.cancel();
    _trayScriptTimer?.cancel();
    _connDebounce?.cancel();
    _downloadResetTimer?.cancel();
    if (shell.isDesktop) {
      try {
        await shell.hideWindow();
      } catch (_) {}
    }
    try {
      await core.close();
    } finally {
      if (shell.isDesktop) {
        try {
          await shell.destroyTray();
        } catch (_) {}
        await shell.destroyWindow();
      }
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _eventSub?.cancel();
    _pollTimer?.cancel();
    _hiddenRefreshTimer?.cancel();
    _trayScriptTimer?.cancel();
    _connDebounce?.cancel();
    _downloadResetTimer?.cancel();
    rates.dispose();
    shell.detachCallbacks();
    super.dispose();
  }
}
