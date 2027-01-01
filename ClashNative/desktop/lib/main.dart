// Isolates the window_manager / tray_manager 0.5.x legacy compat adapter until
// cross-platform migration to the native API completes.
// ignore_for_file: deprecated_member_use

import 'dart:async';
import 'dart:io';
import 'dart:convert';
import 'dart:typed_data' show Endian;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:flutter/rendering.dart' show SemanticsBinding;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:desktop_drop/desktop_drop.dart';
import 'package:file_selector/file_selector.dart';
import 'package:window_manager/legacy.dart';
import 'package:tray_manager/legacy.dart';
import 'package:hotkey_manager/hotkey_manager.dart';
import 'package:sentry_flutter/sentry_flutter.dart';

import 'bridge.dart';
import 'format.dart';
import 'tray_clicks.dart';
import 'allow_lan_gate.dart';
import 'tun_gate.dart';

part 'preferences.dart';
part 'general.dart';
part 'core_tools.dart';
part 'core_page.dart';
part 'profile_tools.dart';
part 'profile_menu.dart';
part 'profile_editor.dart';
part 'proxy_form.dart';
part 'section_navigator.dart';
part 'activity_pages.dart';
part 'choices.dart';

const appReleaseVersion = String.fromEnvironment(
  'CFW_APP_VERSION',
  defaultValue: '2027.01.005',
);
const _defaultSentryDsn = String.fromEnvironment('SENTRY_DSN');
const double kCfwPageHPad = 20.0;
const double kCfwPageVPad = 14.0;
const double kCfwProfilePad = 35.0;
const double kCfwCardPad = 12.0;
const double kCfwControlGap = 8.0;

final _sentryUrlUserinfoRe = RegExp(r'(https?://)[^/@\s]+@');
final _sentryUrlQueryRe = RegExp(r'(https?://[^\s?#]+)\?[^\s#]*');
final _sentrySecretKvRe = RegExp(
  r'\b(secret|token|password|license_key|authorization)=([^&\s;"'
  "'"
  r']+)',
  caseSensitive: false,
);

String _scrubSentryString(String s) {
  if (s.isEmpty) return s;
  final home =
      Platform.environment['USERPROFILE'] ?? Platform.environment['HOME'] ?? '';
  if (home.isNotEmpty) {
    s = s.replaceAll(home, '~');
    final slashed = home.replaceAll(r'\', '/');
    if (slashed != home) s = s.replaceAll(slashed, '~');
  }
  s = s.replaceAllMapped(_sentryUrlUserinfoRe, (m) => '${m[1]}[REDACTED]@');
  s = s.replaceAllMapped(_sentryUrlQueryRe, (m) => '${m[1]}?[REDACTED]');
  s = s.replaceAllMapped(_sentrySecretKvRe, (m) => '${m[1]}=[REDACTED]');
  return s;
}

dynamic _scrubSentryValue(dynamic value) {
  if (value is String) return _scrubSentryString(value);
  if (value is Map) {
    try {
      for (final key in value.keys.toList()) {
        value[key] = _scrubSentryValue(value[key]);
      }
    } catch (_) {
      // Unmodifiable/typed maps are left untouched rather than dropping the event.
    }
    return value;
  }
  if (value is List) {
    try {
      for (var i = 0; i < value.length; i++) {
        value[i] = _scrubSentryValue(value[i]);
      }
    } catch (_) {}
    return value;
  }
  return value;
}

SentryEvent _scrubSentryEvent(SentryEvent event) {
  final msg = event.message;
  if (msg != null) {
    msg.formatted = _scrubSentryString(msg.formatted);
  }
  final tx = event.transaction;
  if (tx != null) {
    event.transaction = _scrubSentryString(tx);
  }
  final serverName = event.serverName;
  if (serverName != null) {
    event.serverName = _scrubSentryString(serverName);
  }
  final extra = event.extra;
  if (extra != null) {
    for (final key in extra.keys.toList()) {
      extra[key] = _scrubSentryValue(extra[key]);
    }
  }
  final contexts = event.contexts;
  for (final key in contexts.keys.toList()) {
    final value = contexts[key];
    if (value is String) {
      contexts[key] = _scrubSentryString(value);
    } else if (value is Map || value is List) {
      contexts[key] = _scrubSentryValue(value);
    }
  }
  final tags = event.tags;
  if (tags != null) {
    for (final key in tags.keys.toList()) {
      tags[key] = _scrubSentryString(tags[key] ?? '');
    }
  }
  final user = event.user;
  if (user != null) {
    if (user.username != null) {
      user.username = _scrubSentryString(user.username!);
    }
    if (user.ipAddress != null) {
      user.ipAddress = _scrubSentryString(user.ipAddress!);
    }
    final data = user.data;
    if (data != null) {
      for (final key in data.keys.toList()) {
        data[key] = _scrubSentryValue(data[key]);
      }
    }
  }
  final request = event.request;
  if (request != null) {
    if (request.url != null) request.url = _scrubSentryString(request.url!);
    if (request.queryString != null) {
      request.queryString = _scrubSentryString(request.queryString!);
    }
    if (request.cookies != null) {
      request.cookies = _scrubSentryString(request.cookies!);
    }
    final headers = request.headers;
    if (headers.isNotEmpty) {
      request.headers = {
        for (final entry in headers.entries)
          entry.key: _scrubSentryString(entry.value),
      };
    }
  }
  final exceptions = event.exceptions;
  if (exceptions != null) {
    for (final e in exceptions) {
      final v = e.value;
      if (v != null) e.value = _scrubSentryString(v);
      final frames = e.stackTrace?.frames ?? const [];
      for (final frame in frames) {
        if (frame.absPath != null) {
          frame.absPath = _scrubSentryString(frame.absPath!);
        }
        if (frame.fileName != null) {
          frame.fileName = _scrubSentryString(frame.fileName!);
        }
      }
    }
  }
  final breadcrumbs = event.breadcrumbs;
  if (breadcrumbs != null) {
    for (final b in breadcrumbs) {
      final m = b.message;
      if (m != null) b.message = _scrubSentryString(m);
      final data = b.data;
      if (data != null) {
        for (final key in data.keys.toList()) {
          data[key] = _scrubSentryValue(data[key]);
        }
      }
    }
  }
  return event;
}

Future<void> main() async {
  SentryWidgetsFlutterBinding.ensureInitialized();
  if (Platform.isWindows) {
    // Expose Windows UI Automation semantics tree at startup.
    SemanticsBinding.instance.ensureSemantics();
  }
  final dsn = _defaultSentryDsn.isNotEmpty
      ? _defaultSentryDsn
      : (Platform.environment['SENTRY_DSN'] ?? '');
  final env =
      Platform.environment['SENTRY_ENVIRONMENT'] ??
      (kDebugMode ? 'development' : 'production');
  final bridge = Bridge();
  unawaited(bridge.start().catchError((_) {}));
  final startInTray = Bridge.startsInTray();
  try {
    await SentryFlutter.init(
      (options) {
        options.dsn = dsn;
        options.release = 'cfw-native-flutter@$appReleaseVersion';
        options.environment = env;
        options.tracesSampleRate = env == 'production' ? 0.1 : 1.0;
        options.sendDefaultPii = false;
        options.beforeSend = (event, hint) => _scrubSentryEvent(event);
      },
      appRunner: () async {
        final tray = await startInTray;
        await windowManager.ensureInitialized();
        final initialDark =
            WidgetsBinding.instance.platformDispatcher.platformBrightness ==
            Brightness.dark;
        await windowManager.setBackgroundColor(
          initialDark ? const Color(0xff2c2a38) : Colors.white,
        );
        await windowManager.waitUntilReadyToShow(
          const WindowOptions(
            size: Size(850, 610),
            minimumSize: Size(850, 603),
            center: true,
            title: 'ModernSparkle Native',
            titleBarStyle: TitleBarStyle.hidden,
          ),
          () async {
            if (tray) return;
            await windowManager.show();
            await windowManager.focus();
          },
        );
        runApp(
          SentryWidget(
            child: Client(startInTray: tray, bridge: bridge),
          ),
        );
      },
    );
  } catch (_) {
    await bridge.stop();
    rethrow;
  }
}

class Client extends StatefulWidget {
  const Client({super.key, this.startInTray = false, this.bridge});
  final bool startInTray;
  final Bridge? bridge;
  @override
  State<Client> createState() => _ClientState();
}

class _ClientState extends State<Client>
    with WindowListener, TrayListener, WidgetsBindingObserver {
  late final Bridge api = widget.bridge ?? Bridge();
  final _trayClicks = TrayClickGate();
  final messenger = GlobalKey<ScaffoldMessengerState>();
  final nav = GlobalKey<NavigatorState>();
  final address = TextEditingController(),
      search = TextEditingController(),
      logFilter = TextEditingController();
  final started = DateTime.now();
  final rates = ValueNotifier<(int, int, int)>((0, 0, 0));
  List<Json> sections = [];
  final sectionAnchors = <String, GlobalKey>{};
  final settingsScroll = ScrollController();
  final proxySearch = TextEditingController();
  final proxyScroll = ScrollController();
  final proxyAnchors = <String, GlobalKey>{};
  String proxyNeedle = '', trayScriptText = '';
  List<String>? previousLogBatch;
  Timer? trayTimer;
  bool hidden = false;
  ui.Image? trayArtwork;
  String? trayArtworkPath;
  bool paintingTray = false, trayNeedsPaint = false;
  int connOffset = 0;
  final connectionScroll = ScrollController();
  final logScroll = ScrollController();
  bool logStickToBottom = true;
  bool logsStopped = false;
  String requestLogLevel = "info";
  Timer? filterTimer;
  final pages = [
    'General',
    'Proxies',
    'Profiles',
    'Logs',
    'Connections',
    'Settings',
    'Core',
  ];
  final cn = ['常规', '代理', '配置', '日志', '连接', '设置', '内核'];
  int page = 0;
  bool sortingMenu = false;
  final Set<String> collapsedGroups = {},
      hideTimeoutGroups = {},
      refreshingProfiles = {},
      testingNodes = {};
  final Map<String, GlobalKey> nodeAnchors = {};
  bool showProxySearch = false;
  String proxyDensity = 'compact';
  ({String code, String summary, String detail})? activeAlert;
  bool alertExpanded = false;
  String lastDownloadUrl = '';
  String lastTrayStateKey = '';
  String downloadButtonState = 'idle';
  int topProxyGroupIndex = 0;
  int? blinkingGroupIndex;
  Timer? blinkTimer, downloadResetTimer;
  String? availableCoreTag;
  String coreStatus = '';
  bool coreStatusError = false;
  bool subconverterRunning = false;
  bool subconverterAvailable = false;
  String subconverterUrl = '';
  Color? _lastWindowBg;
  Json state = {}, groups = {}, connections = {};
  List<dynamic> logs = [];
  Json profileTimes = {};
  Json? editorModel;
  String editingProfile = "";
  bool editingRules = false;
  String boot = '', needle = '', logNeedle = '', sort = 'Time';
  bool busy = false,
      polling = false,
      exiting = false,
      paused = false,
      systemProxy = false,
      serviceHealthy = false,
      pinned = false,
      maximized = false;
  int up = 0, down = 0, prevUp = 0, prevDown = 0, prevTime = 0;
  int? geoProgress;
  Timer? timer;
  String? firewallTarget;
  bool firewallEnabled = false, firewallChecking = false;
  Json get settings => (state['settings'] as Json?) ?? {};
  Json get catalog => (state['catalog'] as Json?) ?? {};
  List<dynamic> get files => catalog['files'] ?? [];
  bool get zh => settings['language'] == 'zh-CN';
  void repaint(VoidCallback change) => setState(change);
  String tr(String eng, String chinese) => zh ? chinese : eng;
  @override
  void initState() {
    super.initState();
    hidden = widget.startInTray;
    WidgetsBinding.instance.addObserver(this);
    windowManager.addListener(this);
    trayManager.addListener(this);
    windowManager.setPreventClose(true);
    api.onGeoProgress = (value) {
      if (mounted && !exiting) setState(() => geoProgress = value);
    };
    // A timed out call may still have changed bridge side state, so pull it again.
    api.onTimeout = (method) {
      // The resync path must not retrigger itself.
      if (method == 'state' ||
          method == 'service-status' ||
          method == 'profile-times') {
        return;
      }
      if (mounted && !exiting) unawaited(sync().catchError((_) {}));
    };
    start();
  }

  Future<void> start() async {
    try {
      await api.start();
      if (exiting) return;
      final initial = await Future.wait<dynamic>([
        api.call('preferences-schema'),
        sync(),
        api.call('proxy-status').catchError((_) => 'false'),
      ]);
      if (exiting) return;
      sections = List<Json>.from(initial[0] as List);
      final active = initial[2] == 'true';
      if (mounted) setState(() => systemProxy = active);
      timer?.cancel();
      timer = Timer.periodic(const Duration(seconds: 1), (_) => poll());
      unawaited(poll().catchError((_) {}));
      if (!exiting) {
        unawaited(setupTray().catchError((_) {}));
        unawaited(configureShortcuts().catchError((_) {}));
        if (settings['hideAfterStartup'] == true &&
            settings['hideTrayIcon'] != true) {
          hidden = true;
          await windowManager.hide();
        }
      }
      if (!exiting && state['profilesLinkPrompt'] == true) {
        if (hidden) {
          hidden = false;
          await windowManager.show();
        }
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && !exiting) unawaited(promptProfilesLink());
        });
      }
    } catch (e) {
      if (mounted) setState(() => boot = e.toString());
      if (hidden && !exiting) {
        hidden = false;
        await windowManager.show();
      }
    }
  }

  Future<void> setupTray() async {
    trayTimer?.cancel();
    if (settings['hideTrayIcon'] == true) {
      await trayManager.destroy();
      return;
    }
    try {
      await refreshTrayIcon();
      await refreshTrayMenu();
      if (Platform.isWindows &&
          enhancedTray.contains('text') &&
          (settings['trayText'] ?? '') == '' &&
          (settings['trayScriptPath'] ?? '') != '') {
        await runTrayScript();
        final seconds = (settings['trayScriptInterval'] as num? ?? 60).toInt();
        if (seconds > 0) {
          trayTimer = Timer.periodic(Duration(seconds: seconds), (_) async {
            try {
              await runTrayScript();
            } catch (e) {
              debugPrint(e.toString());
            }
          });
        }
      }
    } catch (e) {
      debugPrint('Tray: $e');
    }
  }

  void _showFromTray() {
    hidden = false;
    windowManager.show();
    poll();
    windowManager.focus();
  }

  @override
  void onTrayIconMouseDown() {
    if (exiting) return;
    _trayClicks.onMouseDown(
      onSingle: () {
        if (!hidden) {
          hidden = true;
          windowManager.hide();
          return;
        }
        _showFromTray();
      },
      onDouble: _showFromTray,
    );
  }

  @override
  void onTrayIconRightMouseDown() async {
    await refreshTrayMenu();
    await trayManager.popUpContextMenu();
  }

  @override
  void onTrayMenuItemClick(MenuItem item) {
    if (item.key?.startsWith('choice:') == true) {
      final parts = jsonDecode(item.key!.substring(7)) as List;
      operate(
        () => api.call('choice', {'group': parts[0], 'choice': parts[1]}),
      );
    } else if (item.key == 'exit') {
      closeNormally();
    } else if (item.key == 'proxy') {
      operate(() => setProxy(!systemProxy));
    } else if (item.key == 'show') {
      _showFromTray();
    }
  }

  @override
  void onWindowClose() {
    if (settings['hideTrayIcon'] == true) {
      windowManager.minimize();
    } else {
      hidden = true;
      windowManager.hide();
    }
  }

  Future<void> exitClient() async {
    if (exiting) return;
    exiting = true;
    trayTimer?.cancel();
    timer?.cancel();
    filterTimer?.cancel();
    blinkTimer?.cancel();
    downloadResetTimer?.cancel();
    try {
      await api.stop();
    } finally {
      try {
        await windowManager.hide();
      } catch (_) {}
      try {
        await trayManager.destroy();
      } catch (_) {}
      await windowManager.destroy();
    }
  }

  @override
  void dispose() {
    logScroll.dispose();
    timer?.cancel();
    filterTimer?.cancel();
    blinkTimer?.cancel();
    downloadResetTimer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    trayTimer?.cancel();
    settingsScroll.dispose();
    proxySearch.dispose();
    proxyScroll.dispose();
    trayArtwork?.dispose();
    rates.dispose();
    address.dispose();
    search.dispose();
    logFilter.dispose();
    connectionScroll.dispose();
    windowManager.removeListener(this);
    trayManager.removeListener(this);
    _trayClicks.dispose();
    super.dispose();
  }

  @override
  void didChangePlatformBrightness() {
    if (mounted && settings['systemTheme'] == true) setState(() {});
  }

  Future<void> sync() async {
    final data = await api.call('state') as Json;
    serviceHealthy =
        data['settings']?['serviceMode'] == true &&
        await api.call('service-status') == true;
    try {
      final scRaw = data['subconverter'] is Map
          ? data['subconverter'] as Map
          : await api.call('subconverter-status') as Map;
      final sc = Map<String, dynamic>.from(scRaw);
      subconverterRunning = sc['running'] == true;
      subconverterAvailable = sc['available'] == true;
      subconverterUrl = (sc['url'] ?? '').toString();
    } catch (_) {}
    if (page == 2) profileTimes = await api.call('profile-times') as Json;
    if (mounted) {
      setState(() {
        state = data;
        sort = settings["connectionOrder"] as String? ?? "Time";
        if (data['connected'] == true && activeAlert?.code == 'core') {
          activeAlert = null;
        }
      });
    }
    if (Platform.isWindows && settings['hideTrayIcon'] != true) {
      unawaited(refreshTrayIcon().catchError((_) {}));
    }
    if (Platform.isWindows && data['corePath'] != firewallTarget) {
      unawaited(checkFirewall(data['corePath']));
    }
  }

  Future<void> poll() async {
    if (polling || busy || exiting || state.isEmpty) return;
    polling = true;
    try {
      final currentPage = page;
      final cs =
          (currentPage == 4
                  ? await api.call('connection-list', {
                      'text': page == 4 ? needle : '',
                      'key': page == 4 ? sort : 'Host',
                      'offset': page == 4 ? connOffset : 0,
                      'limit': 150,
                      'frozen': paused,
                      'reverse': settings['connectionReverse'] == true,
                    })
                  : await api.call('traffic-totals'))
              as Json;
      if (exiting || !mounted) return;
      final now = DateTime.now().millisecondsSinceEpoch;
      final u = (cs['uploadTotal'] as num?)?.toInt() ?? 0,
          d = (cs['downloadTotal'] as num?)?.toInt() ?? 0;
      if (prevTime != 0 && now > prevTime) {
        up = ((u - prevUp).clamp(0, 1 << 54) * 1000 / (now - prevTime)).round();
        down = ((d - prevDown).clamp(0, 1 << 54) * 1000 / (now - prevTime))
            .round();
      }
      prevTime = now;
      prevUp = u;
      prevDown = d;
      rates.value = (up, down, DateTime.now().difference(started).inSeconds);
      if (Platform.isWindows &&
          settings['hideTrayIcon'] != true &&
          enhancedTray.contains('speed')) {
        await refreshTrayIcon();
      }
      if (currentPage == 4 && page == 4) connections = cs;
      final wasHealthy = serviceHealthy;
      if (page == 1) groups = (await api.call('proxies'))['proxies'] as Json;
      if (page == 3 && !logsStopped) {
        final batch = (await api.call('logs') as List)
            .join()
            .split('\n')
            .where((s) => s.isNotEmpty)
            .toList();
        if (page == 3 && !logsStopped) receiveLogs(batch);
      }
      if (state['connected'] != true || (page == 0 && now ~/ 1000 % 5 == 0)) {
        await sync();
      }
      if (settings['serviceMode'] == true &&
          page == 0 &&
          now ~/ 1000 % 4 == 0) {
        serviceHealthy = await api.call('service-status') == true;
      }
      if (mounted &&
          !exiting &&
          (page == 1 ||
              ((!logsStopped && page == 3) || page == 4) ||
              wasHealthy != serviceHealthy)) {
        setState(() {});
      }
    } catch (e) {
      // Keep the newest failure visible, otherwise a dead bridge looks like a stale disconnect.
      if (mounted && !exiting) {
        setState(() {
          state['connected'] = false;
          state['error'] = e.toString();
        });
      }
    } finally {
      polling = false;
    }
  }

  void receiveLogs(List<String> next) {
    final previous = previousLogBatch;
    if (previous == null) {
      final count = (settings['logPreloadLineCount'] as num? ?? 30).toInt();
      logs = next.skip((next.length - count).clamp(0, next.length)).toList();
    } else {
      // The bridge returns a bounded rolling window. Find its overlap even after rotation.
      var start = 0;
      while (start < previous.length) {
        final common = previous.length - start;
        if (common <= next.length &&
            previous[start] == next.firstOrNull &&
            Iterable<int>.generate(common)
                .every((i) => previous[start + i] == next[i])) {
          break;
        }
        start++;
      }
      logs.addAll(next.skip(previous.length - start));
      if (logs.length > 5000) logs.removeRange(0, logs.length - 5000);
    }
    previousLogBatch = next;
  }

  void notify(String text) {
    messenger.currentState?.hideCurrentSnackBar();
    messenger.currentState?.showSnackBar(SnackBar(content: Text(text)));
  }

  /// One-time prompt: an existing independent copy can merge its locally
  /// added subscriptions into `~/.config/clash` and link to it.
  Future<void> promptProfilesLink() async {
    final legacy = (state['legacyProfiles'] ?? '').toString();
    if (legacy.isEmpty || state['profilesLinkPrompt'] != true) return;
    final ctx = nav.currentContext;
    if (ctx == null) return;
    final choice = await showDialog<bool>(
      context: ctx,
      barrierDismissible: false,
      builder: (c) => AlertDialog(
        title: Text(tr('Link shared subscription profiles', '关联共享订阅目录')),
        content: Text(
          tr(
            'This product currently uses an independent copy. Merge locally added subscriptions and link to the shared catalog?\n\nShared profiles folder: $legacy\n\nThe current copy is kept as a backup.',
            '当前使用独立副本。是否合并本地新增的订阅并关联到共享目录？\n\n共享订阅目录：$legacy\n\n旧副本会保留为备份。',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c, false),
            child: Text(tr('Not now', '暂不')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(c, true),
            child: Text(tr('Merge & Link', '合并并关联')),
          ),
        ],
      ),
    );
    if (exiting || !mounted) return;
    if (choice == true) {
      await operate(() => api.call('link-default-profiles'));
    } else if (choice == false) {
      await operate(() => api.call('dismiss-profiles-link'));
    }
  }

  Future<void> operate(Future<dynamic> Function() op) async {
    if (busy) return;
    setState(() => busy = true);
    try {
      await op();
      await sync();
    } catch (e) {
      notify(e.toString());
    } finally {
      if (mounted) setState(() => busy = false);
    }
    await poll();
  }

  void setting(String key, dynamic val) => operate(() async {
    await api.call('setting', {'key': key, 'value': val});
    await sync();
    if (key.startsWith('shortcut')) await configureShortcuts();
    if (key == 'language' ||
        key == 'mode' ||
        key == 'tun' ||
        key == 'useModeIcons' ||
        key.contains('Tray') ||
        key.startsWith('tray') ||
        key.startsWith('icon')) {
      await setupTray();
    }
  });
  Future<void> setProxy(bool on) async {
    try {
      await api.call(on ? 'proxy-on' : 'proxy-off');
      systemProxy = await api.call('proxy-status') == 'true';
      if (activeAlert?.code == 'port') activeAlert = null;
      if (settings['hideTrayIcon'] != true) await refreshTrayIcon();
    } catch (e) {
      if (on && mounted) {
        setState(() {
          activeAlert = (
            code: 'port',
            summary: tr('Failed to enable system proxy.', '开启系统代理失败。'),
            detail: e.toString(),
          );
        });
      }
      rethrow;
    }
  }

  Future<void> exportDiagnostics() async {
    final nowDt = DateTime.now();
    String two(int n) => n.toString().padLeft(2, '0');
    final stamp =
        '${nowDt.year}${two(nowDt.month)}${two(nowDt.day)}-${two(nowDt.hour)}${two(nowDt.minute)}${two(nowDt.second)}';
    String scrub(String s) => s
        .replaceAllMapped(RegExp(r'(https?://)[^/@\s]+@'), (m) => '${m[1]}[REDACTED]@')
        .replaceAllMapped(RegExp(r'(https?://[^\s?#]+)\?[^\s#]*'), (m) => '${m[1]}?[REDACTED]')
        .replaceAllMapped(
          RegExp(r'\b(secret|token|password|license_key|authorization)=([^&\s;"' "'" r']+)', caseSensitive: false),
          (m) => '${m[1]}=[REDACTED]',
        );
    final safeSettings = <String, dynamic>{};
    for (final entry in settings.entries) {
      final lk = entry.key.toLowerCase();
      if (lk.contains('secret') ||
          lk.contains('token') ||
          lk.contains('password') ||
          lk.contains('auth')) {
        safeSettings[entry.key] = '[REDACTED]';
      } else if (entry.value is String) {
        safeSettings[entry.key] = scrub(entry.value as String);
      } else {
        safeSettings[entry.key] = entry.value;
      }
    }
    var recentLogs = <String>[];
    try {
      final raw = await api.call('logs') as List;
      final lines = raw.join().split('\n').where((l) => l.isNotEmpty).toList();
      recentLogs = lines
          .skip((lines.length - 200).clamp(0, lines.length))
          .map(scrub)
          .toList();
    } catch (_) {}
    final home = (state['home'] ?? '').toString();
    if (home.isEmpty) {
      notify(tr('Home directory is unavailable.', '主目录不可用。'));
      return;
    }
    final logsDir = Directory('$home${Platform.pathSeparator}logs');
    if (!logsDir.existsSync()) logsDir.createSync(recursive: true);
    final fileName = 'diagnostics-$stamp.txt';
    final outFile = File('${logsDir.path}${Platform.pathSeparator}$fileName');
    final alert = activeAlert;
    final buf = StringBuffer()
      ..writeln('ModernSparkle Native Diagnostics')
      ..writeln('Generated: ${nowDt.toIso8601String()}')
      ..writeln('Version: $appReleaseVersion')
      ..writeln('Connected: ${state['connected'] == true}')
      ..writeln('ServiceHealthy: $serviceHealthy')
      ..writeln('SystemProxy: $systemProxy')
      ..writeln('Mode: ${settings['mode'] ?? 'rule'}')
      ..writeln('TUN Enabled: ${settings['tun']?['enable'] == true}')
      ..writeln('Active Alert: ${alert == null ? 'none' : '${alert.code}: ${scrub(alert.summary)}'}')
      ..writeln('')
      ..writeln('--- Settings (redacted) ---')
      ..writeln(const JsonEncoder.withIndent('  ').convert(safeSettings))
      ..writeln('')
      ..writeln('--- Recent Logs (${recentLogs.length} lines) ---')
      ..writeln(recentLogs.join('\n'));
    await outFile.writeAsString(buf.toString());
    notify(tr('Diagnostics exported: $fileName', '诊断包已导出：$fileName'));
    unawaited(api.call('open-logs').catchError((_) {}));
  }

  void _cycleNativeMode() {
    const order = ['rule', 'global', 'direct'];
    final cur = (settings['mode'] ?? 'rule').toString();
    final idx = order.indexOf(cur);
    setting('mode', order[(idx + 1) % order.length]);
  }

  Future<String?> prompt(
    String title,
    String initial, {
    bool multi = false,
  }) async {
    final ctl = TextEditingController(text: initial);
    final value = await showDialog<String>(
      context: nav.currentContext!,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: SizedBox(
          width: multi ? 600 : 360,
          child: TextField(
            controller: ctl,
            autofocus: true,
            style: multi
                ? TextStyle(
                    fontSize: (settings["editorFontSize"] as num? ?? 13)
                        .toDouble(),
                    fontFamily: "monospace",
                  )
                : null,
            minLines: multi ? 12 : 1,
            maxLines: multi ? 20 : 1,
            onSubmitted: multi ? null : (v) => Navigator.pop(ctx, v),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(tr('Cancel', '取消')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, ctl.text),
            child: Text(tr('Save', '保存')),
          ),
        ],
      ),
    );
    return value;
  }

  Future<bool> confirm(String msg) async =>
      await showDialog<bool>(
        context: nav.currentContext!,
        builder: (ctx) => AlertDialog(
          content: Text(msg),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(tr('Cancel', '取消')),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(tr('Confirm', '确认')),
            ),
          ],
        ),
      ) ??
      false;
  @override
  Widget build(BuildContext context) {
    final theme = settings['theme'] ?? 'light';
    final dark = settings['systemTheme'] == true
        ? WidgetsBinding.instance.platformDispatcher.platformBrightness ==
              Brightness.dark
        : theme == 'dark' || theme == 'cyberpunk';
    final festival = settings['systemTheme'] != true && theme == 'festival';
    final cyber = settings['systemTheme'] != true && theme == 'cyberpunk';
    final foreground = festival
        ? const Color(0xffb72d29)
        : cyber
        ? const Color(0xff5ce5db)
        : dark
        ? Colors.white
        : Colors.black;
    final background = festival
        ? const Color(0xfff8b74f)
        : cyber
        ? const Color(0xff171527)
        : dark
        ? const Color(0xff2c2a38)
        : Colors.white;
    if (_lastWindowBg != background) {
      _lastWindowBg = background;
      unawaited(
        windowManager.setBackgroundColor(background).catchError((_) {}),
      );
    }
    final rail = festival
        ? const Color(0xffffc76d)
        : cyber
        ? const Color(0xff26223a)
        : dark
        ? const Color(0xff42424e)
        : const Color(0xfff5f5f5);
    final customFont = (settings['fontFamily'] as String? ?? '').trim();
    final fontFallback = <String>[
      'MiSans',
      'TwemojiMozilla',
      if (settings['useSystemEmoji'] != false)
        Platform.isWindows ? 'Segoe UI Emoji' : 'Noto Color Emoji',
    ];
    final base = ThemeData(
      useMaterial3: false,
      brightness: dark ? Brightness.dark : Brightness.light,
      colorSchemeSeed: const Color(0xff41b883),
      fontFamily: customFont.isNotEmpty ? customFont : 'MiSans',
      fontFamilyFallback: fontFallback,
      visualDensity: VisualDensity.compact,
    );
    const regular = TextStyle(fontVariations: [ui.FontVariation('wght', 330)]);
    const medium = TextStyle(fontVariations: [ui.FontVariation('wght', 380)]);
    // MiSans names 330 Regular and 380 Medium in its variable-font instance table.
    final usesMiSans =
        customFont.isEmpty || customFont.toLowerCase() == 'misans';
    final typography = usesMiSans
        ? base.textTheme.merge(
            const TextTheme(
              bodyLarge: regular,
              bodyMedium: regular,
              bodySmall: regular,
              labelLarge: regular,
              labelMedium: regular,
              labelSmall: regular,
              titleLarge: medium,
              titleMedium: regular,
              titleSmall: regular,
              headlineLarge: medium,
              headlineMedium: medium,
              headlineSmall: medium,
              displayLarge: medium,
              displayMedium: medium,
              displaySmall: medium,
            ),
          )
        : base.textTheme;
    return MaterialApp(
      locale: zh ? const Locale('zh', 'CN') : const Locale('en'),
      supportedLocales: const [Locale('en'), Locale('zh', 'CN')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      navigatorKey: nav,
      navigatorObservers: [SentryNavigatorObserver()],
      scaffoldMessengerKey: messenger,
      debugShowCheckedModeBanner: false,
      theme: base.copyWith(
        textTheme: typography.apply(
          bodyColor: foreground,
          displayColor: foreground,
          fontFamilyFallback: fontFallback,
        ),
        dividerColor: dark ? const Color(0xff554f4f) : const Color(0xffdcdcdc),
        scaffoldBackgroundColor: background,
        colorScheme: base.colorScheme.copyWith(
          primary: settings['systemTheme'] != true && theme == 'festival'
              ? const Color(0xffb13a34)
              : settings['systemTheme'] != true && theme == 'cyberpunk'
              ? const Color(0xff39dad8)
              : dark
              ? const Color(0xff6ed8a5)
              : const Color(0xff16734f),
        ),
      ),
      home: Builder(
        builder: (ctx) => Scaffold(
          body: Column(
            children: [
              Container(
                height: 25,
                color: festival
                    ? const Color(0xffe8a84a)
                    : cyber
                    ? const Color(0xff282038)
                    : dark
                    ? const Color(0xff343442)
                    : const Color(0xffebebeb),
                child: Row(
                  children: [
                    Expanded(
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onPanStart: (_) => windowManager.startDragging(),
                        onDoubleTap: _maximize,
                        child: const SizedBox.expand(),
                      ),
                    ),
                    for (final item in [
                      (
                        pinned ? Icons.push_pin : Icons.push_pin_outlined,
                        () async {
                          await windowManager.setAlwaysOnTop(!pinned);
                          if (mounted) setState(() => pinned = !pinned);
                        },
                        pinned
                            ? tr('Unpin window', '取消置顶')
                            : tr('Pin window', '置顶窗口'),
                        pinned ? const Color(0xff0c7d9d) : null,
                        false,
                      ),
                      (
                        Icons.remove,
                        windowManager.minimize,
                        tr('Minimize', '最小化'),
                        null,
                        false,
                      ),
                      (
                        maximized ? Icons.close_fullscreen : Icons.crop_square,
                        _maximize,
                        tr('Maximize', '最大化'),
                        null,
                        false,
                      ),
                      (
                        Icons.close,
                        onWindowClose,
                        tr('Close', '关闭'),
                        null,
                        true,
                      ),
                    ])
                      SizedBox(
                        width: 44,
                        child: IconButton(
                          padding: EdgeInsets.zero,
                          iconSize: 16,
                          tooltip: item.$3,
                          style: item.$5
                              ? IconButton.styleFrom(
                                  hoverColor: const Color(0xd7ff5050),
                                  shape: const RoundedRectangleBorder(),
                                )
                              : null,
                          icon: Icon(item.$1, color: item.$4),
                          onPressed: item.$2,
                        ),
                      ),
                  ],
                ),
              ),
              Expanded(
                child: Row(
                  children: [
                    SizedBox(
                      width: 170,
                      child: ColoredBox(
                        color: rail,
                        child: Column(
                          children: [
                            Padding(
                              padding: const EdgeInsets.fromLTRB(8, 8, 8, 2),
                              child: Container(
                                width: double.infinity,
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 6,
                                  vertical: 5,
                                ),
                                decoration: BoxDecoration(
                                  color: dark
                                      ? const Color(0xff343442)
                                      : Colors.white,
                                  borderRadius: BorderRadius.circular(6),
                                  border: Border.all(
                                    color:
                                        (activeAlert != null ||
                                                (state.isNotEmpty &&
                                                    state['connected'] != true))
                                            ? const Color(0xffe74949)
                                                .withValues(alpha: 0.55)
                                            : Theme.of(ctx).dividerColor,
                                  ),
                                ),
                                child: Wrap(
                                  spacing: 4,
                                  runSpacing: 4,
                                  crossAxisAlignment: WrapCrossAlignment.center,
                                  children: [
                                    Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Icon(
                                          Icons.circle,
                                          size: 8,
                                          color: state.isEmpty
                                              ? const Color(0xffc77700)
                                              : state['connected'] == true
                                              ? const Color(0xff41b883)
                                              : const Color(0xffe74949),
                                        ),
                                        const SizedBox(width: 4),
                                        Text(
                                          state.isEmpty
                                              ? tr('Connecting', '连接中')
                                              : state['connected'] == true
                                              ? tr('Running', '运行中')
                                              : tr('Stopped', '未连接'),
                                          style: TextStyle(
                                            fontSize: 10.5,
                                            fontWeight: FontWeight.w600,
                                            color: state.isEmpty
                                                ? const Color(0xffc77700)
                                                : state['connected'] == true
                                                ? const Color(0xff41b883)
                                                : const Color(0xffe74949),
                                          ),
                                        ),
                                      ],
                                    ),
                                    InkWell(
                                      borderRadius: BorderRadius.circular(4),
                                      onTap: state['connected'] == true && !busy
                                          ? () => operate(
                                              () => setProxy(!systemProxy),
                                            )
                                          : null,
                                      child: Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 5,
                                          vertical: 2,
                                        ),
                                        decoration: BoxDecoration(
                                          color:
                                              (settings['tun']?['enable'] ==
                                                          true
                                                      ? const Color(0xff16a34a)
                                                      : systemProxy
                                                      ? const Color(0xff3482ff)
                                                      : Colors.grey)
                                                  .withValues(alpha: 0.14),
                                          borderRadius:
                                              BorderRadius.circular(4),
                                        ),
                                        child: Text(
                                          settings['tun']?['enable'] == true
                                              ? 'TUN'
                                              : systemProxy
                                              ? tr('Proxy', '代理开')
                                              : tr('Off', '代理关'),
                                          style: TextStyle(
                                            fontSize: 10,
                                            fontWeight: FontWeight.w600,
                                            color:
                                                settings['tun']?['enable'] ==
                                                    true
                                                ? const Color(0xff16a34a)
                                                : systemProxy
                                                ? const Color(0xff3482ff)
                                                : null,
                                          ),
                                        ),
                                      ),
                                    ),
                                    InkWell(
                                      borderRadius: BorderRadius.circular(4),
                                      onTap: state['connected'] == true && !busy
                                          ? _cycleNativeMode
                                          : null,
                                      child: Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 5,
                                          vertical: 2,
                                        ),
                                        decoration: BoxDecoration(
                                          color: Colors.grey.withValues(
                                            alpha: 0.14,
                                          ),
                                          borderRadius:
                                              BorderRadius.circular(4),
                                        ),
                                        child: Text(
                                          optionLabel(
                                            (settings['mode'] ?? 'rule')
                                                .toString(),
                                          ),
                                          style: const TextStyle(fontSize: 10),
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                            pageHeader(
                              padding: 0,
                              child: ValueListenableBuilder(
                                valueListenable: rates,
                                builder: (_, v, _) => Column(
                                  mainAxisAlignment:
                                      MainAxisAlignment.spaceEvenly,
                                  children: [
                                    for (final speed in [
                                      ('↑', v.$1),
                                      ('↓', v.$2),
                                    ])
                                      Row(
                                        mainAxisAlignment:
                                            MainAxisAlignment.center,
                                        children: [
                                          Text(speed.$1),
                                          SizedBox(
                                            width: 60,
                                            child: Text(
                                              traffic(speed.$2)
                                                  .split(' ')
                                                  .first,
                                              textAlign: TextAlign.center,
                                            ),
                                          ),
                                          SizedBox(
                                            width: 32,
                                            child: Text(
                                              '${traffic(speed.$2).split(' ').last}/s',
                                              style: const TextStyle(
                                                fontSize: 12,
                                              ),
                                            ),
                                          ),
                                        ],
                                      ),
                                  ],
                                ),
                              ),
                            ),
                            SizedBox(
                              height:
                                  (MediaQuery.sizeOf(ctx).height - 25 - 80 - 66)
                                      .clamp(140.0, 399.0),
                              child: sideMenu(ctx, rail, background, dark),
                            ),
                            const Divider(height: 1),
                            Expanded(
                              child: Column(
                                mainAxisAlignment: MainAxisAlignment.end,

                                children: [
                                  if (sortingMenu)
                                    TextButton(
                                      onPressed: () =>
                                          repaint(() => sortingMenu = false),
                                      child: Text(tr('Stop Sorting', '结束排序')),
                                    ),
                                  if (!sortingMenu)
                                    ValueListenableBuilder(
                                      valueListenable: rates,
                                      builder: (_, v, _) {
                                        final d = Duration(seconds: v.$3);
                                        String digits(int x) =>
                                            x.toString().padLeft(2, '0');
                                        return Text(
                                          (settings['runTimeFormat']
                                                      as String? ??
                                                  'hh : mm : ss')
                                              .replaceAll(
                                                'hh',
                                                digits(d.inHours),
                                              )
                                              .replaceAll(
                                                'mm',
                                                digits(
                                                  d.inMinutes.remainder(60),
                                                ),
                                              )
                                              .replaceAll(
                                                'ss',
                                                digits(
                                                  d.inSeconds.remainder(60),
                                                ),
                                              ),
                                          style: const TextStyle(fontSize: 16),
                                        );
                                      },
                                    ),
                                  const SizedBox(height: 6),
                                  InkWell(
                                    onTap: () =>
                                        operate(() => api.call('open-logs')),
                                    child: Padding(
                                      padding: const EdgeInsets.symmetric(
                                        vertical: 4,
                                      ),
                                      child: Row(
                                        mainAxisAlignment:
                                            MainAxisAlignment.center,
                                        children: [
                                          Icon(
                                            Icons.circle,
                                            size: 12,
                                            color: state['connected'] == true
                                                ? const Color(0xff41b883)
                                                : Colors.red,
                                          ),
                                          const SizedBox(width: 6),
                                          Text(
                                            state['connected'] == true
                                                ? tr('Connected', '已连接')
                                                : tr('Disconnected', '未连接'),
                                            style: const TextStyle(
                                              fontSize: 12,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                  const SizedBox(height: 8),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    Expanded(
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          state.isEmpty && boot.isNotEmpty
                              ? Center(
                                  child: Column(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      SelectableText(boot),
                                      button(tr('Retry', '重试'), () {
                                        setState(() => boot = '');
                                        start();
                                      }),
                                    ],
                                  ),
                                )
                              : state.isEmpty
                              ? Padding(
                                  padding: const EdgeInsets.all(24),
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Row(
                                        children: [
                                          const SizedBox(
                                            width: 14,
                                            height: 14,
                                            child: CircularProgressIndicator(
                                              strokeWidth: 2,
                                            ),
                                          ),
                                          const SizedBox(width: 10),
                                          Text(
                                            tr(
                                              'Connecting to core…',
                                              '正在连接内核…',
                                            ),
                                            style: const TextStyle(
                                              fontSize: 14,
                                              fontWeight: FontWeight.w500,
                                            ),
                                          ),
                                        ],
                                      ),
                                      const SizedBox(height: 18),
                                      for (final w in [220.0, 420.0, 360.0])
                                        Padding(
                                          padding: const EdgeInsets.only(
                                            bottom: 12,
                                          ),
                                          child: Container(
                                            width: w,
                                            height: 22,
                                            decoration: BoxDecoration(
                                              color: dark
                                                  ? const Color(0xff3c3a4b)
                                                  : const Color(0xffeeeeee),
                                              borderRadius:
                                                  BorderRadius.circular(6),
                                            ),
                                          ),
                                        ),
                                    ],
                                  ),
                                )
                              : switch (page) {
                                  0 => general(),
                                  1 => proxies(),
                                  2 => profiles(),
                                  3 => logPage(),
                                  4 => connectionPage(),
                                  5 => settingsPage(),
                                  _ => corePage(),
                                },
                          if (busy)
                            const Positioned(
                              left: 0,
                              right: 0,
                              top: 0,
                              child: LinearProgressIndicator(minHeight: 2),
                            ),
                          if (activeAlert != null ||
                              (state['connected'] == false &&
                                  (state['error'] ?? '').toString().isNotEmpty))
                            Positioned(
                              left: 16,
                              right: 16,
                              top: 8,
                              child: Material(
                                elevation: 4,
                                shadowColor: Colors.black26,
                                color:
                                    Theme.of(ctx).brightness == Brightness.dark
                                    ? const Color(0xff35282c)
                                    : const Color(0xfffff8f8),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(6),
                                  side: BorderSide(
                                    color: const Color(0xffe74949)
                                        .withValues(alpha: .45),
                                  ),
                                ),
                                clipBehavior: Clip.antiAlias,
                                child: Padding(
                                  padding: const EdgeInsets.fromLTRB(
                                    12,
                                    8,
                                    12,
                                    8,
                                  ),
                                  child: Column(
                                    mainAxisSize: MainAxisSize.min,
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Row(
                                        children: [
                                          const Icon(
                                            Icons.error_outline,
                                            size: 16,
                                            color: Color(0xffe74949),
                                          ),
                                          const SizedBox(width: 6),
                                          Expanded(
                                            child: Semantics(
                                              liveRegion: true,
                                              child: Text(
                                                activeAlert?.summary ??
                                                    state['error'].toString(),
                                                maxLines:
                                                    alertExpanded ? 5 : 1,
                                                overflow: TextOverflow.ellipsis,
                                                style: const TextStyle(
                                                  fontSize: 12.5,
                                                  fontWeight: FontWeight.w600,
                                                  color: Color(0xffe74949),
                                                ),
                                              ),
                                            ),
                                          ),
                                          IconButton(
                                            tooltip: alertExpanded
                                                ? tr('Hide', '收起')
                                                : tr('Details', '详情'),
                                            padding: EdgeInsets.zero,
                                            constraints:
                                                const BoxConstraints.tightFor(
                                                  width: 26,
                                                  height: 26,
                                                ),
                                            icon: Icon(
                                              alertExpanded
                                                  ? Icons.expand_less
                                                  : Icons.expand_more,
                                              size: 16,
                                              color: const Color(0xffe74949),
                                            ),
                                            onPressed: () => repaint(
                                              () => alertExpanded =
                                                  !alertExpanded,
                                            ),
                                          ),
                                          if (activeAlert != null)
                                            IconButton(
                                              tooltip: tr('Dismiss', '忽略'),
                                              padding: EdgeInsets.zero,
                                              constraints:
                                                  const BoxConstraints.tightFor(
                                                    width: 26,
                                                    height: 26,
                                                  ),
                                              icon: const Icon(
                                                Icons.close,
                                                size: 15,
                                                color: Color(0xffe74949),
                                              ),
                                              onPressed: () => repaint(
                                                () => activeAlert = null,
                                              ),
                                            ),
                                        ],
                                      ),
                                      if (alertExpanded) ...[
                                        const SizedBox(height: 6),
                                        ConstrainedBox(
                                          constraints: const BoxConstraints(
                                            maxHeight: 84,
                                          ),
                                          child: SingleChildScrollView(
                                            child: SelectableText(
                                              activeAlert?.detail ??
                                                  state['error'].toString(),
                                              style: const TextStyle(
                                                fontSize: 12,
                                                color: Color(0xffe74949),
                                              ),
                                            ),
                                          ),
                                        ),
                                      ],
                                      const SizedBox(height: 6),
                                      Wrap(
                                        spacing: 6,
                                        runSpacing: 6,
                                        children: [
                                          OutlinedButton(
                                            onPressed: () => operate(
                                              () => state['connected'] == true
                                                  ? sync()
                                                  : api.call('restart'),
                                            ),
                                            child: Text(tr('Retry', '重试')),
                                          ),
                                          OutlinedButton(
                                            onPressed: () =>
                                                repaint(() => page = 3),
                                            child: Text(
                                              tr('View Logs', '看日志'),
                                            ),
                                          ),
                                          OutlinedButton(
                                            onPressed: exportDiagnostics,
                                            child: Text(
                                              tr('Diagnostics', '导出诊断包'),
                                            ),
                                          ),
                                          if (page == 0)
                                            OutlinedButton(
                                              onPressed: () async {
                                                if (await confirm(
                                                  tr(
                                                    'config.yaml and country.mmdb will be removed.',
                                                    '将重置运行配置并恢复内置 GeoIP 数据库，是否继续？',
                                                  ),
                                                )) {
                                                  await operate(
                                                    () => api.call(
                                                      'repair-core',
                                                    ),
                                                  );
                                                }
                                              },
                                              child: Text(
                                                tr('Try to repair', '尝试修复'),
                                              ),
                                            ),
                                        ],
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _maximize() async {
    final isMax = await windowManager.isMaximized();
    if (isMax) {
      await windowManager.unmaximize();
    } else {
      await windowManager.maximize();
    }
    if (mounted) setState(() => maximized = !isMax);
  }

  Widget button(String label, VoidCallback action) =>
      TextButton(onPressed: busy ? null : action, child: Text(label));
  String optionLabel(String v) {
    if (v == 'en') return 'English';
    if (v == 'zh-CN') return '简体中文';
    const labels = {
      'info': '信息',
      'warning': '警告',
      'error': '错误',
      'debug': '调试',
      'silent': '静默',
      'global': '全局',
      'rule': '规则',
      'direct': '直连',
      'script': '脚本',
      'light': '浅色',
      'dark': '深色',
      'Host': '主机',
      'Upload': '上传',
      'Download': '下载',
    };
    return zh ? labels[v] ?? v : v;
  }

  Future<void> localImport() async {
    final f = await openFile(
      acceptedTypeGroups: [
        const XTypeGroup(label: 'YAML', extensions: ['yaml', 'yml']),
      ],
    );
    if (f != null) await operate(() => api.call('import', {'path': f.path}));
  }

  Future<void> edit(Json f) async {
    try {
      final old = await api.call('read', {'id': f['time']}) as String;
      final text = await editDocument(f['name'], old, 'yaml', internal: true);
      if (text != null) {
        await operate(() => api.call('edit', {'id': f['time'], 'text': text}));
      }
    } catch (e) {
      notify(e.toString());
    }
  }

  Widget profiles() {
    if (editorModel != null) {
      return CfwProfileEditor(
        key: ValueKey((editingProfile, editingRules)),
        model: editorModel!,
        rulesView: editingRules,
        chinese: zh,
        cancel: () => repaint(() => editorModel = null),
        refreshProvider: (name) async {
          await api.call('refresh-rule-provider', {'name': name});
        },
        save: (changes) async {
          await api.call('profile-model-save', {
            'id': editingProfile,
            'text': editorModel!['revision'],
            'value': changes,
          });
          if (mounted) repaint(() => editorModel = null);
          await sync();
        },
      );
    }
    return DropTarget(
      onDragDone: (d) => operate(() async {
        for (final f in d.files) {
          await api.call('import', {'path': f.path});
        }
      }),
      child: LayoutBuilder(
        builder: (ctx, box) {
          const pad = kCfwProfilePad;
          Widget command(String label, VoidCallback tap, {Color? color}) =>
              Padding(
                padding: const EdgeInsets.only(left: 10),
                child: ElevatedButton(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: color ?? const Color(0xff7e7b7b),
                    foregroundColor: Colors.white,
                    minimumSize: const Size(0, 45),
                    visualDensity: VisualDensity.standard,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(3),
                    ),
                  ),
                  onPressed: busy ? null : tap,
                  child: Text(label, style: const TextStyle(fontSize: 14)),
                ),
              );
          final input = TextField(
            controller: address,
            onSubmitted: (_) => download(),
            decoration: InputDecoration(
              isDense: true,

              contentPadding: const EdgeInsets.symmetric(
                horizontal: 10,
                vertical: 12,
              ),
              enabledBorder: OutlineInputBorder(
                borderSide: BorderSide(color: Colors.grey.shade300),
                borderRadius: BorderRadius.circular(4),
              ),
              focusedBorder: OutlineInputBorder(
                borderSide: const BorderSide(color: Colors.grey),
                borderRadius: BorderRadius.circular(4),
              ),
              hintText: tr('Download from a URL', '从订阅地址下载'),
              suffixIcon: ValueListenableBuilder(
                valueListenable: address,
                builder: (_, v, _) => IconButton(
                  icon: Icon(
                    v.text.isEmpty
                        ? Icons.content_copy
                        : Icons.backspace_outlined,
                    size: 18,
                  ),
                  tooltip: v.text.isEmpty
                      ? tr('Paste', '粘贴')
                      : tr('Clear', '清空'),
                  onPressed: () async {
                    if (v.text.isNotEmpty) {
                      address.clear();
                    } else {
                      address.text =
                          (await Clipboard.getData('text/plain'))?.text ?? '';
                    }
                  },
                ),
              ),
            ),
          );
          final columns = ((box.maxWidth - pad * 2 + 12) / 307).floor().clamp(
            1,
            6,
          );
          final downloadLabel = switch (downloadButtonState) {
            'loading' => tr('Downloading', '下载中'),
            'success' => tr('Success!', '下载成功'),
            'error' => tr('Error!', '下载失败'),
            _ => tr('Download', '下载'),
          };
          final downloadColor = switch (downloadButtonState) {
            'success' => const Color(0xff8ade4e),
            'error' => const Color(0xffec2658),
            _ => const Color(0xff7e7b7b),
          };
          return Column(
            children: [
              pageHeader(
                padding: pad,
                child: Row(
                  children: [
                    Expanded(child: SizedBox(height: 45, child: input)),
                    command(downloadLabel, download, color: downloadColor),
                    command(
                      tr('Update All', '全部更新'),
                      () => operate(() async {
                        for (final f in files.where((f) => f['url'] != '')) {
                          final pid = f['time'] as String;
                          repaint(() => refreshingProfiles.add(pid));
                          try {
                            await api.call('refresh', {'id': pid});
                          } finally {
                            if (mounted) {
                              repaint(() => refreshingProfiles.remove(pid));
                            }
                          }
                        }
                      }),
                    ),
                    command(tr('Import', '导入'), localImport),
                    if (subconverterAvailable)
                      command(
                        tr('Convert', '转换'),
                        () => promptConvertSubscription(ctx),
                      ),
                  ],
                ),
              ),
              Expanded(
                child: ListView.builder(
                  padding: EdgeInsets.fromLTRB(
                    pad + 1,
                    kCfwPageVPad,
                    (pad - 9).clamp(0.0, pad),
                    kCfwPageHPad,
                  ),
                  itemCount: (files.length / columns).ceil(),
                  itemBuilder: (_, rowIndex) => Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: IntrinsicHeight(
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          for (var col = 0; col < columns; col++) ...[
                            if (col > 0) const SizedBox(width: 12),
                            Expanded(
                              child: rowIndex * columns + col < files.length
                                  ? profileCard(
                                      files[rowIndex * columns + col],
                                      rowIndex * columns + col,
                                    )
                                  : const SizedBox(),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Future<void> promptConvertSubscription(BuildContext context) async {
    if (!subconverterAvailable || busy) return;
    final urlCtrl = TextEditingController(text: address.text);
    var target = 'clash';
    try {
      final go = await showDialog<bool>(
        context: context,
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, setLocal) => AlertDialog(
            title: Text(tr('Convert Subscription', '转换订阅')),
            content: SizedBox(
              width: 420,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextField(
                    controller: urlCtrl,
                    decoration: const InputDecoration(labelText: 'URL'),
                    autofocus: true,
                  ),
                  const SizedBox(height: 12),
                  DropdownButtonFormField<String>(
                    value: target,
                    decoration: InputDecoration(
                      labelText: tr('Target', '目标'),
                    ),
                    items: const [
                      DropdownMenuItem(value: 'clash', child: Text('clash')),
                      DropdownMenuItem(value: 'clashr', child: Text('clashr')),
                    ],
                    onChanged: (v) => setLocal(() => target = v ?? 'clash'),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: Text(tr('Cancel', '取消')),
              ),
              TextButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: Text(tr('Download', '下载')),
              ),
            ],
          ),
        ),
      );
      if (go != true || urlCtrl.text.trim().isEmpty) return;
      downloadResetTimer?.cancel();
      setState(() {
        busy = true;
        downloadButtonState = 'loading';
      });
      try {
        await api.call('profiles-convert-download', {
          'url': urlCtrl.text.trim(),
          'key': target,
        });
        address.clear();
        await sync();
        if (mounted) setState(() => downloadButtonState = 'success');
      } catch (e) {
        if (mounted) {
          setState(() => downloadButtonState = 'error');
          notify(e.toString());
        }
      } finally {
        if (mounted) setState(() => busy = false);
        downloadResetTimer = Timer(const Duration(seconds: 3), () {
          if (mounted) setState(() => downloadButtonState = 'idle');
        });
      }
      await poll();
    } finally {
      urlCtrl.dispose();
    }
  }

  void download() {
    if (busy || address.text.trim().isEmpty) return;
    downloadResetTimer?.cancel();
    setState(() {
      busy = true;
      downloadButtonState = 'loading';
    });
    () async {
      try {
        await api.call('download', {'url': address.text.trim()});
        address.clear();
        await sync();
        if (mounted) setState(() => downloadButtonState = 'success');
      } catch (e) {
        if (mounted) {
          setState(() => downloadButtonState = 'error');
          notify(e.toString());
        }
      } finally {
        if (mounted) setState(() => busy = false);
        downloadResetTimer = Timer(const Duration(seconds: 3), () {
          if (mounted) setState(() => downloadButtonState = 'idle');
        });
      }
      await poll();
    }();
  }

  Future<void> refreshOneProfile(String id) => operate(() async {
    repaint(() => refreshingProfiles.add(id));
    try {
      await api.call('refresh', {'id': id});
    } finally {
      if (mounted) repaint(() => refreshingProfiles.remove(id));
    }
  });

  Future<void> loadProfileTimes() async {
    try {
      final times = await api.call('profile-times') as Json;
      if (mounted && page == 2 && !exiting) {
        setState(() => profileTimes = times);
      }
    } catch (_) {}
  }

  (String, String, bool) profileSubtitleParts(Json f) {
    final url = (f['url'] ?? '').toString();
    final uri = url.isEmpty ? null : Uri.tryParse(url);
    final host = url.isEmpty
        ? tr('Local file', '本地文件')
        : uri == null || uri.host.isEmpty
        ? tr('Empty host', '无主机名')
        : uri.host;
    final time = profileTimes[f['time']] as num?;
    if (time == null) return (host, '', false);
    final age = DateTime.now().difference(
      DateTime.fromMillisecondsSinceEpoch(time.toInt() * 1000),
    );
    final days = age.inDays, hours = age.inHours, min = age.inMinutes;
    final relative = time == 0
        ? tr('Missing file', '文件缺失')
        : days > 0
        ? tr('$days d', '$days 天')
        : hours > 0
        ? tr('$hours h', '$hours 小时')
        : min > 0
        ? tr('$min min', '$min 分钟')
        : tr('a few seconds', '几秒前');
    final interval = (f['interval'] as num?)?.toInt() ?? 0;
    final stale = interval > 0 && time > 0 && age.inHours >= interval;
    return (host, ' ($relative)', stale);
  }

  Widget profileCard(Json f, int i) {
    final sub = f['subInfo'] as Json? ?? {};
    num total = sub['total'] ?? 0,
        used = (sub['download'] ?? 0) + (sub['upload'] ?? 0),
        end = sub['expire'] ?? 0;
    final id = f['time'] as String, active = catalog['index'] == i;
    final dark = Theme.of(nav.currentContext!).brightness == Brightness.dark;
    final subtitle = profileSubtitleParts(f);
    final expired =
        end > 0 && end * 1000 < DateTime.now().millisecondsSinceEpoch;
    final card = Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          width: 4,
          margin: const EdgeInsets.symmetric(vertical: 2),
          decoration: BoxDecoration(
            color: active
                ? (dark ? const Color(0xff00aa00) : const Color(0xff41b883))
                : (dark ? const Color(0x2fc7c7c7) : const Color(0x2f4b4b4b)),
            borderRadius: BorderRadius.circular(10),
          ),
        ),
        const SizedBox(width: 4),
        Expanded(
          child: Material(
            color: dark ? const Color(0x0dffffff) : const Color(0x0d292929),
            borderRadius: BorderRadius.circular(3),
            child: InkWell(
              onTap: () => operate(() => api.call('select', {'id': id})),
              onSecondaryTapDown: (d) => showProfileMenu(f, d.globalPosition),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(10, 4, 5, 4),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Tooltip(
                            message: f['name'],
                            child: Text(
                              f['name'],
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(fontSize: 15),
                            ),
                          ),
                          const SizedBox(height: 2),
                          Tooltip(
                            message: (f['url'] ?? '').toString(),
                            child: Text.rich(
                              TextSpan(
                                text: subtitle.$1,
                                style: TextStyle(
                                  fontSize: 13,
                                  color: dark
                                      ? const Color(0xffa7a7a7)
                                      : Colors.grey,
                                ),
                                children: [
                                  if (subtitle.$2.isNotEmpty)
                                    TextSpan(
                                      text: subtitle.$2,
                                      style: TextStyle(
                                        color: subtitle.$3
                                            ? const Color(0xfffa4949)
                                            : null,
                                      ),
                                    ),
                                ],
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          if (total > 0) ...[
                            const SizedBox(height: 4),
                            Wrap(
                              spacing: 10,
                              children: [
                                Text(
                                  traffic(used),
                                  style: TextStyle(
                                    fontSize: 11,
                                    color: dark
                                        ? const Color(0xffa7a7a7)
                                        : Colors.grey,
                                  ),
                                ),
                                Text(
                                  traffic(total),
                                  style: TextStyle(
                                    fontSize: 11,
                                    color: dark
                                        ? const Color(0xffa7a7a7)
                                        : Colors.grey,
                                  ),
                                ),
                                if (end > 0)
                                  Text(
                                    stamp(end).substring(0, 10),
                                    style: TextStyle(
                                      fontSize: 11,
                                      color: expired
                                          ? const Color(0xfffa4949)
                                          : (dark
                                                ? const Color(0xffa7a7a7)
                                                : Colors.grey),
                                    ),
                                  ),
                              ],
                            ),
                            const SizedBox(height: 3),
                            ClipRRect(
                              borderRadius: BorderRadius.circular(3),
                              child: LinearProgressIndicator(
                                value: (used / total).clamp(0, 1),
                                minHeight: 3,
                                color: dark
                                    ? const Color(0xff92484e)
                                    : const Color(0xfff57983),
                                backgroundColor: dark
                                    ? const Color(0xff5a5a5a)
                                    : const Color(0xffe2e2e2),
                              ),
                            ),
                          ] else if (end > 0) ...[
                            const SizedBox(height: 3),
                            Text(
                              '${expired ? tr("Expired", "已到期") : tr("Expires", "到期时间")}  ${stamp(end).substring(0, 10)}',
                              style: TextStyle(
                                fontSize: 11,
                                color: expired
                                    ? const Color(0xfffa4949)
                                    : (dark
                                          ? const Color(0xffa7a7a7)
                                          : Colors.grey),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                    IconButton(
                      padding: EdgeInsets.zero,
                      constraints: const BoxConstraints.tightFor(
                        width: 30,
                        height: 30,
                      ),
                      iconSize: 18,
                      tooltip: f['url'] == ''
                          ? tr('Edit', '编辑')
                          : tr('Update', '更新'),
                      icon: f['url'] == ''
                          ? const Icon(Icons.code)
                          : refreshingProfiles.contains(id)
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.refresh),
                      onPressed: () =>
                          f['url'] == '' ? edit(f) : refreshOneProfile(id),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ],
    );
    return DragTarget<String>(
      onAcceptWithDetails: (v) {
        final ids = files.map((f) => f['time'] as String).toList();
        ids.remove(v.data);
        ids.insert(i, v.data);
        operate(() => api.call('reorder', {'order': ids}));
      },
      builder: (ctx, a, r) => LongPressDraggable<String>(
        data: id,
        feedback: Material(
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Text(f['name']),
          ),
        ),
        child: card,
      ),
    );
  }
}
