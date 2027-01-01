import 'dart:async';
import 'dart:io' show Platform;

import 'package:dynamic_color/dynamic_color.dart';
import 'package:flutter/rendering.dart' show SemanticsBinding;
import 'package:material_ui/material_ui.dart';

import 'src/core/app_state.dart';
import 'src/core/core_client.dart';
import 'src/core/core_ffi.dart';
import 'src/core/models.dart';
import 'src/core/platform_shell.dart';
import 'src/core/vpn_channel.dart';
import 'src/i18n/strings.dart';
import 'src/theme/theme.dart';
import 'src/views/connections_view.dart';
import 'src/views/core_view.dart';
import 'src/views/general_view.dart';
import 'src/views/logs_view.dart';
import 'src/views/profiles_view.dart';
import 'src/views/proxies_view.dart';
import 'src/views/rules_view.dart';
import 'src/views/settings_view.dart';
import 'src/widgets/cm_widgets.dart';

Future<void> main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();
  if (Platform.isWindows) {
    // Expose Windows UI Automation semantics tree without waiting for an
    // assistive-tech WM_GETOBJECT trigger.
    SemanticsBinding.instance.ensureSemantics();
  }
  runApp(
    ClashModernApp(
      core: FfiCoreClient(),
      shell: createDefaultPlatformShell(),
      vpn: VpnChannel(),
      cli: CliOptions.parse(args),
    ),
  );
}

class ClashModernApp extends StatefulWidget {
  const ClashModernApp({
    super.key,
    this.core,
    this.shell,
    this.vpn,
    this.cli,
    this.app,
    this.autoInitialize = true,
  });

  final CoreClient? core;
  final PlatformShell? shell;
  final VpnChannel? vpn;
  final CliOptions? cli;

  /// Fully wired state, used by tests to inject a mock core client and
  /// platform overrides. When null the widget builds one from the parts above.
  final AppState? app;

  /// Set false when the injected [app] is already initialized.
  final bool autoInitialize;

  @override
  State<ClashModernApp> createState() => _ClashModernAppState();
}

class _ClashModernAppState extends State<ClashModernApp> {
  late final AppState app;
  final GlobalKey<NavigatorState> _navKey = GlobalKey<NavigatorState>();
  bool _booted = false;
  bool _bootFailed = false;
  bool _ownsApp = false;
  AppLifecycleListener? _lifecycle;
  String? _lightThemeKey;
  ThemeData? _lightTheme;
  String? _darkThemeKey;
  ThemeData? _darkTheme;
  String _rootStateKey = '';

  String _computeRootStateKey() {
    return [
      _booted,
      _bootFailed,
      app.bootError.isNotEmpty,
      _resolveDark(),
      app.settings['systemTheme'] == true,
      app.zh,
      (app.settings['fontFamily'] ?? '').toString(),
      app.settings['androidDynamicColor'] != false,
      app.isAndroid,
    ].join('|');
  }

  void _onRootStateChanged() {
    final next = _computeRootStateKey();
    if (next != _rootStateKey && mounted) {
      _rootStateKey = next;
      setState(() {});
    }
  }

  @override
  void initState() {
    super.initState();
    _ownsApp = widget.app == null;
    app =
        widget.app ??
        AppState(
          core: widget.core ?? FfiCoreClient(),
          shell: widget.shell ?? createDefaultPlatformShell(),
          vpn: widget.vpn ?? VpnChannel(),
          cli: widget.cli ?? const CliOptions(),
        );
    // Android depends on this for correct backgrounding behaviour: pauses the
    // poll loop and trims memory off-screen, and rebinds the VPN state when
    // the app comes back (including after the user revokes VPN from settings).
    _lifecycle = AppLifecycleListener(
      onStateChange: (state) {
        if (app.isAndroid) {
          // Aggressive: pause polling/memory when not in the foreground and
          // rebind VPN state on resume (covers permission revocation).
          app.setAppPaused(state != AppLifecycleState.resumed);
        } else if (state == AppLifecycleState.hidden ||
            state == AppLifecycleState.paused) {
          app.setAppPaused(true);
        } else if (state == AppLifecycleState.resumed) {
          app.setAppPaused(false);
        }
      },
    );
    app.addListener(_onRootStateChanged);
    if (!widget.autoInitialize || app.initialized) {
      _booted = true;
    } else {
      unawaited(_bootstrap());
    }
    _rootStateKey = _computeRootStateKey();
  }

  @override
  void dispose() {
    app.removeListener(_onRootStateChanged);
    _lifecycle?.dispose();
    if (_ownsApp) app.dispose();
    super.dispose();
  }

  bool _resolveDark() {
    if (app.settings['systemTheme'] == true) {
      return WidgetsBinding.instance.platformDispatcher.platformBrightness ==
          Brightness.dark;
    }
    final theme = (app.settings['theme'] ?? 'light').toString();
    return theme == 'dark' || theme == 'cyberpunk';
  }

  Future<void> _bootstrap() async {
    // Start creating the window immediately with the default palette. Engine
    // initialization proceeds in parallel; hideAfterStartup waits for it.
    Future<void>? windowReady;
    if (app.shell.isDesktop) {
      windowReady = app.shell.initializeWindow(
        startInTray: false,
        dark: false,
        backgroundColor: CmTokens.forSkin(
          android: app.isAndroid,
          dark: false,
        ).bgCanvas,
      );
      unawaited(windowReady.catchError((_) {}));
    }
    try {
      await app.initialize(windowReady: windowReady);
      if (windowReady != null) await windowReady;
      _bootFailed = app.bootError.isNotEmpty;
    } catch (_) {
      _bootFailed = true;
    }
    if (mounted) {
      setState(() => _booted = true);
      if (app.profilesLinkPrompt) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) unawaited(_maybePromptProfilesLink());
        });
      }
    }
  }

  Future<void> _retryBootstrap() async {
    if (mounted) setState(() => _bootFailed = false);
    try {
      await app.initialize();
    } catch (_) {
      // AppState records bootError and notifies listeners.
    }
    if (!mounted) return;
    setState(() {
      _booted = true;
      _bootFailed = app.bootError.isNotEmpty;
    });
  }

  /// One-time prompt: an existing independent copy can merge its locally
  /// added subscriptions into `~/.config/clash` and link to it.
  Future<void> _maybePromptProfilesLink() async {
    if (!mounted || !app.profilesLinkPrompt || app.isAndroid) return;
    final legacy = app.legacyProfiles;
    if (legacy.isEmpty) return;
    final ctx = _navKey.currentContext;
    if (ctx == null) return;
    final zh = app.zh;
    final link = await showDialog<bool>(
      context: ctx,
      barrierDismissible: false,
      builder: (c) => AlertDialog(
        title: Text(zh ? '关联共享订阅目录' : 'Link shared subscription profiles'),
        content: Text(
          zh
              ? '当前使用独立副本。是否合并本地新增的订阅并关联到共享目录？\n\n关联后三款产品共用同一份订阅目录：\n$legacy\n\n旧副本会保留为备份。'
              : 'This product currently uses an independent copy. Merge locally added subscriptions and link to the shared catalog?\n\nAll three products will share one profiles folder:\n$legacy\n\nThe current copy is kept as a backup.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c, false),
            child: Text(zh ? '暂不' : 'Not now'),
          ),
          CmActionButton(
            label: zh ? '合并并关联' : 'Merge & Link',
            primary: true,
            onPressed: () => Navigator.pop(c, true),
          ),
        ],
      ),
    );
    if (link == true) {
      await app.linkDefaultProfiles();
    } else {
      await app.dismissProfilesLink();
    }
  }

  @override
  Widget build(BuildContext context) {
    final dark = _resolveDark();
    final fontFamily = (app.settings['fontFamily'] ?? '').toString();

    return DynamicColorBuilder(
      builder: (lightDynamic, darkDynamic) {
        // Material You parity (Android): recolor accents from the system
        // palette when the dashboard setting allows it. Off-platform the
        // builder hands back null and the brand palette is used.
        final useDynamic =
            app.isAndroid && app.settings['androidDynamicColor'] != false;

        Widget home;
        if (!_booted && app.isAndroid) {
          home = const _SplashPage();
        } else if (_bootFailed || app.bootError.isNotEmpty) {
          home = _BootErrorPage(app: app, onRetry: _retryBootstrap);
        } else {
          home = AppShell(app: app);
        }

        final lightKey = [
          app.isAndroid,
          fontFamily,
          useDynamic ? lightDynamic?.primary : null,
          useDynamic ? lightDynamic?.primaryContainer : null,
          useDynamic ? lightDynamic?.onPrimaryContainer : null,
          useDynamic ? lightDynamic?.onPrimary : null,
        ].join('|');
        if (_lightTheme == null || _lightThemeKey != lightKey) {
          _lightThemeKey = lightKey;
          _lightTheme = CmTheme.build(
            dark: false,
            android: app.isAndroid,
            customFontFamily: fontFamily,
            dynamicAccent: useDynamic ? lightDynamic?.primary : null,
            dynamicAccentContainer: useDynamic
                ? lightDynamic?.primaryContainer
                : null,
            dynamicOnAccentContainer: useDynamic
                ? lightDynamic?.onPrimaryContainer
                : null,
            dynamicOnPrimary: useDynamic ? lightDynamic?.onPrimary : null,
          );
        }

        final darkKey = [
          app.isAndroid,
          fontFamily,
          useDynamic ? darkDynamic?.primary : null,
          useDynamic ? darkDynamic?.primaryContainer : null,
          useDynamic ? darkDynamic?.onPrimaryContainer : null,
          useDynamic ? darkDynamic?.onPrimary : null,
        ].join('|');
        if (_darkTheme == null || _darkThemeKey != darkKey) {
          _darkThemeKey = darkKey;
          _darkTheme = CmTheme.build(
            dark: true,
            android: app.isAndroid,
            customFontFamily: fontFamily,
            dynamicAccent: useDynamic ? darkDynamic?.primary : null,
            dynamicAccentContainer: useDynamic
                ? darkDynamic?.primaryContainer
                : null,
            dynamicOnAccentContainer: useDynamic
                ? darkDynamic?.onPrimaryContainer
                : null,
            dynamicOnPrimary: useDynamic ? darkDynamic?.onPrimary : null,
          );
        }

        return MaterialApp(
          title: 'ModernSparkle',
          restorationScopeId: 'modernsparkle',
          navigatorKey: _navKey,
          debugShowCheckedModeBanner: false,
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          supportedLocales: const [Locale('en'), Locale('zh')],
          locale: app.zh ? const Locale('zh') : null,
          theme: _lightTheme,
          darkTheme: _darkTheme,
          themeMode: app.settings['systemTheme'] == true
              ? ThemeMode.system
              : (dark ? ThemeMode.dark : ThemeMode.light),
          home: home,
        );
      },
    );
  }
}

class _SplashPage extends StatelessWidget {
  const _SplashPage();

  @override
  Widget build(BuildContext context) {
    final tokens = CmTokens.of(context);
    return Scaffold(
      backgroundColor: tokens.bgCanvas,
      body: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const CmBrandMark(size: 40),
            const SizedBox(height: 16),
            Text(
              'ModernSparkle',
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w600,
                color: tokens.inkPrimary,
              ),
            ),
            const SizedBox(height: 18),
            SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                color: tokens.accentSignal,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _BootErrorPage extends StatelessWidget {
  const _BootErrorPage({required this.app, required this.onRetry});

  final AppState app;
  final Future<void> Function() onRetry;

  @override
  Widget build(BuildContext context) {
    final tokens = CmTokens.of(context);
    final s = S(app.zh);
    final inUse = app.bootError.contains('already in use');
    return Scaffold(
      backgroundColor: tokens.bgCanvas,
      body: CmEmptyState(
        icon: Icons.error_outline,
        title: inUse
            ? s.t('The data directory is busy', '数据目录被占用')
            : s.t('ModernSparkle failed to start', 'ModernSparkle 启动失败'),
        subtitle: app.bootError.isEmpty
            ? s.t('The core engine could not be opened.', '无法打开内核引擎。')
            : (inUse
                  ? s.t(
                      'Another ModernSparkle instance is using this data directory. Retry stops our VPN service first, then opens the engine.',
                      '另一个 ModernSparkle 实例正在使用同一数据目录。重试会先停止本应用的 VPN 服务，再打开内核。',
                    )
                  : app.bootError),
        actionLabel: s.t('Retry', '重试'),
        onAction: () => unawaited(onRetry()),
      ),
    );
  }
}

/// Routes between the desktop rail layout and the mobile bottom-nav layout.
class AppShell extends StatefulWidget {
  const AppShell({super.key, required this.app});

  final AppState app;

  @override
  State<AppShell> createState() => _AppShellState();
}

class _AppShellState extends State<AppShell> {
  Timer? _toastTimer;
  String _shownToast = '';

  @override
  void initState() {
    super.initState();
    widget.app.addListener(_onAppChanged);
  }

  @override
  void didUpdateWidget(covariant AppShell oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.app != widget.app) {
      oldWidget.app.removeListener(_onAppChanged);
      widget.app.addListener(_onAppChanged);
    }
  }

  @override
  void dispose() {
    _toastTimer?.cancel();
    widget.app.removeListener(_onAppChanged);
    super.dispose();
  }

  void _onAppChanged() {
    final toast = widget.app.statusToast;
    if (toast.isNotEmpty && toast != _shownToast) {
      _shownToast = toast;
      _toastTimer?.cancel();
      _toastTimer = Timer(const Duration(milliseconds: 2600), () {
        if (mounted) {
          setState(() => _shownToast = '');
          widget.app.clearToast();
        }
      });
    }
    if (mounted) {
      setState(() {});
    }
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (ctx, box) {
        final size = MediaQuery.sizeOf(ctx);
        final mobile =
            !widget.app.isAndroid && box.maxWidth < CmTheme.mobileBreakpoint;
        if (widget.app.isAndroid) {
          if (size.shortestSide >= 600) {
            return _AndroidTabletShell(app: widget.app, toast: _shownToast);
          }
          return _MobileRoot(app: widget.app, toast: _shownToast);
        }
        return mobile
            ? _MobileRoot(app: widget.app, toast: _shownToast)
            : _DesktopShell(app: widget.app, toast: _shownToast);
      },
    );
  }
}

Widget buildPage(AppState app, AppPage page) {
  switch (page) {
    case AppPage.general:
      return GeneralView(app: app);
    case AppPage.proxies:
      return ProxiesView(app: app);
    case AppPage.profiles:
      return ProfilesView(app: app);
    case AppPage.logs:
      return LogsView(app: app);
    case AppPage.connections:
      return ConnectionsView(app: app);
    case AppPage.rules:
      return RulesView(app: app);
    case AppPage.settings:
      return SettingsView(app: app);
    case AppPage.core:
      return CoreView(app: app);
  }
}

bool _showCoreError(AppState app) => app.activeAlert != null;

String _alertCategoryLabel(S s, String code) {
  switch (code) {
    case 'tun':
      return s.t('TUN', 'TUN');
    case 'port':
      return s.t('Port', '端口');
    case 'subscription':
      return s.t('Profile', '订阅');
    default:
      return s.t('Core', '内核');
  }
}

void _cycleProxyMode(AppState app) {
  const order = ['rule', 'global', 'direct'];
  final cur = (app.settings['mode'] ?? 'rule').toString();
  final idx = order.indexOf(cur);
  final next = order[(idx + 1) % order.length];
  unawaited(app.setSetting('mode', next));
}

class _ErrorBanner extends StatelessWidget {
  const _ErrorBanner({required this.app, super.key});

  final AppState app;

  @override
  Widget build(BuildContext context) {
    final s = S(app.zh);
    final alert = app.activeAlert;
    if (alert == null) return const SizedBox.shrink();
    return CmInlineAlertBar(
      categoryLabel: _alertCategoryLabel(s, alert.code),
      summary: alert.summary,
      detail: alert.detail,
      zh: app.zh,
      onRetry: () => unawaited(app.retryAlert()),
      onViewLogs: () => unawaited(app.selectPage(AppPage.logs)),
      onExportDiagnostics: () => unawaited(app.exportDiagnostics()),
      onDismiss: alert.dismissible ? app.dismissAlert : null,
    );
  }
}

class _BootSkeleton extends StatelessWidget {
  const _BootSkeleton({required this.zh});

  final bool zh;

  @override
  Widget build(BuildContext context) {
    final tokens = CmTokens.of(context);
    Widget bar(double width, double height) => Container(
      width: width,
      height: height,
      decoration: BoxDecoration(
        color: tokens.secondaryVariant,
        borderRadius: BorderRadius.circular(CmTheme.controlRadius),
      ),
    );
    return Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              SizedBox(
                width: 14,
                height: 14,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: tokens.accentSignal,
                ),
              ),
              const SizedBox(width: 10),
              Text(
                zh ? '正在连接内核…' : 'Connecting to core…',
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w500,
                  color: tokens.inkMuted,
                ),
              ),
            ],
          ),
          const SizedBox(height: 18),
          bar(220, 26),
          const SizedBox(height: 20),
          CmSurface(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                bar(double.infinity, 20),
                const SizedBox(height: 14),
                bar(double.infinity, 20),
                const SizedBox(height: 14),
                bar(280, 20),
                const SizedBox(height: 14),
                bar(double.infinity, 20),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _ToastPill extends StatelessWidget {
  const _ToastPill({required this.message, super.key});

  final String message;

  @override
  Widget build(BuildContext context) {
    final tokens = CmTokens.of(context);
    return Align(
      alignment: Alignment.topCenter,
      child: IgnorePointer(
        child: Padding(
          padding: const EdgeInsets.only(top: 10),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
            constraints: const BoxConstraints(maxWidth: 520),
            decoration: BoxDecoration(
              color: tokens.bgSurface,
              borderRadius: BorderRadius.circular(CmTheme.controlRadius),
              border: Border.all(color: tokens.border),
            ),
            child: Text(
              message,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 12.5, color: tokens.inkPrimary),
            ),
          ),
        ),
      ),
    );
  }
}

class _DesktopShell extends StatelessWidget {
  const _DesktopShell({required this.app, required this.toast});

  final AppState app;
  final String toast;

  @override
  Widget build(BuildContext context) {
    final tokens = CmTokens.of(context);
    return Scaffold(
      backgroundColor: tokens.bgCanvas,
      body: Column(
        children: [
          _TitleBar(app: app),
          Expanded(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _DesktopRail(app: app),
                Container(width: 1, color: tokens.border),
                Expanded(
                  child: Column(
                    children: [
                      if (_showCoreError(app))
                        _ErrorBanner(
                          key: const ValueKey('error-banner'),
                          app: app,
                        ),
                      Expanded(
                        child: Stack(
                          children: [
                            Positioned.fill(
                              child: app.booting
                                  ? _BootSkeleton(zh: app.zh)
                                  : buildPage(app, app.page),
                            ),
                            if (toast.isNotEmpty)
                              _ToastPill(
                                key: const ValueKey('toast'),
                                message: toast,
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
        ],
      ),
    );
  }
}

class _TitleBar extends StatelessWidget {
  const _TitleBar({required this.app});

  final AppState app;

  @override
  Widget build(BuildContext context) {
    final tokens = CmTokens.of(context);
    return Container(
      height: CmTheme.titlebarHeight,
      color: tokens.bgRail,
      child: Row(
        children: [
          Expanded(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onPanStart: (_) => unawaited(app.shell.startDragging()),
              onDoubleTap: app.toggleMaximize,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 10),
                child: Row(
                  children: [
                    const CmBrandMark(size: 14),
                    const SizedBox(width: 8),
                    Text(
                      'ModernSparkle',
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w500,
                        color: tokens.inkMuted,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          _TitleButton(
            icon: app.pinned ? Icons.push_pin : Icons.push_pin_outlined,
            active: app.pinned,
            tooltip: S(app.zh).t('Pin', '置顶'),
            key: const ValueKey('titlebar-pin'),
            onTap: app.togglePin,
          ),
          _TitleButton(
            icon: Icons.remove,
            tooltip: S(app.zh).t('Minimize', '最小化'),
            key: const ValueKey('titlebar-min'),
            onTap: app.shell.minimizeWindow,
          ),
          _TitleButton(
            icon: app.maximized ? Icons.filter_none : Icons.crop_square,
            tooltip: app.maximized
                ? S(app.zh).t('Restore', '还原')
                : S(app.zh).t('Maximize', '最大化'),
            key: const ValueKey('titlebar-max'),
            onTap: app.toggleMaximize,
          ),
          _TitleButton(
            icon: Icons.close,
            tooltip: S(app.zh).t('Close', '关闭'),
            key: const ValueKey('titlebar-close'),
            onTap: app.handleCloseButton,
          ),
        ],
      ),
    );
  }
}

class _TitleButton extends StatelessWidget {
  const _TitleButton({
    required this.icon,
    required this.tooltip,
    required this.onTap,
    this.active = false,
    super.key,
  });

  final IconData icon;
  final String tooltip;
  final Future<void> Function() onTap;
  final bool active;

  @override
  Widget build(BuildContext context) {
    final tokens = CmTokens.of(context);
    return Tooltip(
      message: tooltip,
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          onTap: () => unawaited(onTap()),
          child: SizedBox(
            width: 40,
            height: CmTheme.titlebarHeight,
            child: Icon(
              icon,
              size: 13,
              color: active ? tokens.accentSignal : tokens.inkMuted,
            ),
          ),
        ),
      ),
    );
  }
}

class _AndroidTabletShell extends StatelessWidget {
  const _AndroidTabletShell({required this.app, required this.toast});

  final AppState app;
  final String toast;

  @override
  Widget build(BuildContext context) {
    final s = S(app.zh);
    final tokens = CmTokens.of(context);
    final labels = <String>[
      s.t('General', '常规'),
      s.t('Proxies', '代理'),
      s.t('Profiles', '配置'),
      s.t('Logs', '日志'),
      s.t('Connections', '连接'),
      s.t('Rules', '规则'),
      s.t('Settings', '设置'),
      s.t('Core', '内核'),
    ];
    return PopScope(
      canPop: app.page == AppPage.proxies,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && app.page != AppPage.proxies) {
          unawaited(app.vpn.moveTaskToBack());
        }
      },
      child: Scaffold(
        backgroundColor: tokens.bgCanvas,
        body: SafeArea(
          child: Row(
            children: [
              Container(
                width: 96,
                color: tokens.bgRail,
                child: Column(
                  children: [
                    const SizedBox(height: 12),
                    const CmBrandMark(size: 28),
                    const SizedBox(height: 8),
                    Icon(
                      Icons.circle,
                      size: 8,
                      color: app.connected
                          ? tokens.accentSignal
                          : tokens.inkMuted,
                    ),
                    const SizedBox(height: 8),
                    Expanded(
                      child: ListView(
                        padding: const EdgeInsets.symmetric(horizontal: 6),
                        children: [
                          for (final (i, (page, icon))
                              in _DesktopRail._navItems.indexed)
                            Padding(
                              padding: const EdgeInsets.only(bottom: 4),
                              child: Material(
                                color: app.page == page
                                    ? tokens.bgSurface
                                    : Colors.transparent,
                                borderRadius: BorderRadius.circular(12),
                                clipBehavior: Clip.antiAlias,
                                child: InkWell(
                                  key: ValueKey('android-rail-${page.name}'),
                                  borderRadius: BorderRadius.circular(12),
                                  onTap: () => unawaited(app.selectPage(page)),
                                  child: SizedBox(
                                    height: 60,
                                    child: Center(
                                      child: Column(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Icon(
                                            icon,
                                            size: 21,
                                            color: app.page == page
                                                ? tokens.accentSignal
                                                : tokens.inkMuted,
                                          ),
                                          const SizedBox(height: 3),
                                          Text(
                                            labels[i],
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: TextStyle(
                                              fontSize: 10.5,
                                              color: app.page == page
                                                  ? tokens.inkPrimary
                                                  : tokens.inkMuted,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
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
              Container(width: 1, color: tokens.border),
              Expanded(
                child: Column(
                  children: [
                    if (_showCoreError(app)) _ErrorBanner(app: app),
                    Expanded(
                      child: Stack(
                        children: [
                          Positioned.fill(child: buildPage(app, app.page)),
                          if (toast.isNotEmpty) _ToastPill(message: toast),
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
}

class _DesktopRail extends StatelessWidget {
  const _DesktopRail({required this.app});

  final AppState app;

  static const _navItems = <(AppPage, IconData)>[
    (AppPage.general, Icons.dashboard_outlined),
    (AppPage.proxies, Icons.hub_outlined),
    (AppPage.profiles, Icons.folder_copy_outlined),
    (AppPage.logs, Icons.article_outlined),
    (AppPage.connections, Icons.cable),
    (AppPage.rules, Icons.rule),
    (AppPage.settings, Icons.tune),
    (AppPage.core, Icons.memory),
  ];

  @override
  Widget build(BuildContext context) {
    final s = S(app.zh);
    final tokens = CmTokens.of(context);
    final labels = <String>[
      s.t('General', '常规'),
      s.t('Proxies', '代理'),
      s.t('Profiles', '配置'),
      s.t('Logs', '日志'),
      s.t('Connections', '连接'),
      s.t('Rules', '规则'),
      s.t('Settings', '设置'),
      s.t('Core', '内核'),
    ];

    return Container(
      width: CmTheme.railWidth,
      color: tokens.bgRail,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const SizedBox(height: 8),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10),
            child: CmStatusCapsule(
              booting: app.booting,
              connected: app.connected,
              systemProxy: app.systemProxy,
              tunActive: app.settings['tun']?['enable'] == true,
              modeLabel: s.optionLabel(
                (app.settings['mode'] ?? 'rule').toString(),
              ),
              hasError: app.activeAlert != null,
              zh: app.zh,
              onToggleProxy: () =>
                  unawaited(app.setSystemProxy(!app.systemProxy)),
              onCycleMode: () => _cycleProxyMode(app),
              onTapAlert: () => unawaited(app.selectPage(AppPage.logs)),
            ),
          ),
          const SizedBox(height: 8),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14),
            child: ValueListenableBuilder<(int up, int down, int elapsed)>(
              valueListenable: app.rates,
              builder: (_, rate, _) {
                final upParts = formatRateParts(rate.$1);
                final downParts = formatRateParts(rate.$2);
                Widget rateRow(String arrow, (String, String) parts) {
                  return SizedBox(
                    height: 19,
                    child: Row(
                      children: [
                        Text(
                          arrow,
                          style: TextStyle(
                            fontSize: 12,
                            color: tokens.inkMuted,
                          ),
                        ),
                        const SizedBox(width: 6),
                        Text(
                          parts.$1,
                          style: CmTheme.tabular(
                            TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w500,
                              color: tokens.inkPrimary,
                            ),
                          ),
                        ),
                        const SizedBox(width: 3),
                        Text(
                          parts.$2,
                          style: TextStyle(
                            fontSize: 10.5,
                            color: tokens.inkMuted,
                          ),
                        ),
                      ],
                    ),
                  );
                }

                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [rateRow('↑', upParts), rateRow('↓', downParts)],
                );
              },
            ),
          ),
          const SizedBox(height: 10),
          Divider(color: tokens.border, height: 1),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.symmetric(vertical: 6),
              children: [
                for (final (i, (page, icon)) in _navItems.indexed)
                  _RailItem(
                    key: ValueKey('rail-${page.name}'),
                    icon: icon,
                    label: labels[i],
                    selected: app.page == page,
                    onTap: () => unawaited(app.selectPage(page)),
                  ),
              ],
            ),
          ),
          Divider(color: tokens.border, height: 1),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            child: ValueListenableBuilder<(int up, int down, int elapsed)>(
              valueListenable: app.rates,
              builder: (_, rate, _) {
                final pattern =
                    (app.settings['runTimeFormat'] ?? 'hh : mm : ss')
                        .toString();
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // FittedBox keeps the tabular clock inside the 144px
                    // rail interior even with wide fallback fonts.
                    FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: Alignment.centerLeft,
                      child: Text(
                        formatSessionClock(rate.$3, pattern),
                        style: CmTheme.tabular(
                          TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w500,
                            color: tokens.inkPrimary,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 4),
                    Row(
                      children: [
                        Icon(
                          Icons.circle,
                          size: 8,
                          color: app.connected
                              ? tokens.accentSignal
                              : tokens.error,
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            app.connected
                                ? s.t('Connected', '已连接')
                                : s.t('Disconnected', '未连接'),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 11.5,
                              color: tokens.inkMuted,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

class _RailItem extends StatefulWidget {
  const _RailItem({
    required this.icon,
    required this.label,
    required this.selected,
    required this.onTap,
    super.key,
  });

  final IconData icon;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  State<_RailItem> createState() => _RailItemState();
}

class _RailItemState extends State<_RailItem> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final tokens = CmTokens.of(context);
    final br = BorderRadius.circular(CmTheme.controlRadius);
    final showFocusRing =
        _focused &&
        FocusManager.instance.highlightMode == FocusHighlightMode.traditional;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 1),
      child: Material(
        color: widget.selected ? tokens.accentContainer : Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: br,
          side: showFocusRing
              ? BorderSide(color: tokens.accentSignal, width: 1.5)
              : BorderSide.none,
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          borderRadius: br,
          onTap: widget.onTap,
          onFocusChange: (f) {
            if (_focused != f && mounted) setState(() => _focused = f);
          },
          child: SizedBox(
            height: 34,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: Row(
                children: [
                  const SizedBox(width: 11),
                  Icon(
                    widget.icon,
                    size: 15,
                    color: widget.selected
                        ? tokens.accentSignal
                        : tokens.inkMuted,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      widget.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: widget.selected
                            ? FontWeight.w600
                            : FontWeight.w400,
                        color: widget.selected
                            ? tokens.accentSignal
                            : tokens.inkMuted,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _MobileShell extends StatelessWidget {
  const _MobileShell({
    required this.app,
    required this.toast,
    required this.onBack,
  });

  final AppState app;
  final String toast;
  final VoidCallback onBack;

  static const _trafficPages = [
    AppPage.connections,
    AppPage.logs,
    AppPage.rules,
  ];

  static const _morePages = [AppPage.settings, AppPage.core];

  int get _navIndex {
    switch (app.page) {
      case AppPage.general:
        return 0;
      case AppPage.proxies:
        return 1;
      case AppPage.profiles:
        return 2;
      case AppPage.connections:
      case AppPage.logs:
      case AppPage.rules:
        return 3;
      case AppPage.settings:
      case AppPage.core:
        return 4;
    }
  }

  Widget _moreBody(S s, BuildContext context) {
    final tokens = CmTokens.of(context);
    final body = _moreTabIndex == 0
        ? buildPage(app, AppPage.settings)
        : buildPage(app, AppPage.core);
    return Column(
      children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          decoration: BoxDecoration(
            color: tokens.bgRail,
            border: Border(bottom: BorderSide(color: tokens.border)),
          ),
          child: Row(
            children: [
              Expanded(
                child: CmSegmentedSelect<int>(
                  value: _moreTabIndex,
                  items: const [0, 1],
                  height: 44,
                  label: (i) => [s.t('Settings', '设置'), s.t('Core', '内核')][i],
                  onChanged: (i) => unawaited(app.selectPage(_morePages[i])),
                ),
              ),
            ],
          ),
        ),
        Expanded(child: body),
      ],
    );
  }

  /// Index within the Live group. Derived from the active page so direct
  /// [AppState.selectPage] navigation stays in sync with the strip.
  int get _trafficTabIndex {
    switch (app.page) {
      case AppPage.connections:
        return 0;
      case AppPage.logs:
        return 1;
      case AppPage.rules:
        return 2;
      default:
        return 0;
    }
  }

  /// Index within the More group (Settings / Core).
  int get _moreTabIndex => app.page == AppPage.core ? 1 : 0;

  Widget _trafficBody(S s, BuildContext context) {
    final tokens = CmTokens.of(context);
    Widget body;
    switch (_trafficTabIndex) {
      case 1:
        body = LogsView(app: app, hideHeaderTitle: true);
      case 2:
        body = RulesView(app: app, hideHeaderTitle: true);
      default:
        body = ConnectionsView(app: app, hideHeaderTitle: true);
    }
    return Column(
      children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          decoration: BoxDecoration(
            color: tokens.bgRail,
            border: Border(bottom: BorderSide(color: tokens.border)),
          ),
          child: Row(
            children: [
              Expanded(
                child: CmSegmentedSelect<int>(
                  value: _trafficTabIndex,
                  items: const [0, 1, 2],
                  height: 44,
                  label: (i) => [
                    s.t('Connections', '连接'),
                    s.t('Logs', '日志'),
                    s.t('Rules', '规则'),
                  ][i],
                  onChanged: (i) => unawaited(app.selectPage(_trafficPages[i])),
                ),
              ),
            ],
          ),
        ),
        Expanded(child: body),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = S(app.zh);
    final tokens = CmTokens.of(context);

    Widget body;
    switch (_navIndex) {
      case 0:
        body = buildPage(app, AppPage.general);
      case 1:
        body = buildPage(app, AppPage.proxies);
      case 2:
        body = buildPage(app, AppPage.profiles);
      case 3:
        body = _trafficBody(s, context);
      default:
        body = _moreBody(s, context);
    }

    return Scaffold(
      backgroundColor: tokens.bgCanvas,
      body: SafeArea(
        bottom: false,
        child: Column(
          children: [
            _MobileTopBar(
              app: app,
              title: _pageTitle(s, app.page),
              onBack: onBack,
            ),
            if (_showCoreError(app))
              _ErrorBanner(key: const ValueKey('error-banner'), app: app),
            Expanded(
              child: Stack(
                children: [
                  Positioned.fill(child: body),
                  if (toast.isNotEmpty) _ToastPill(message: toast),
                ],
              ),
            ),
            if (app.isAndroid)
              _AndroidThumbDock(app: app, onHome: onBack),
          ],
        ),
      ),
    );
  }
}

String _pageTitle(S s, AppPage page) {
  switch (page) {
    case AppPage.general:
      return s.t('General', '常规');
    case AppPage.proxies:
      return s.t('Proxies', '代理');
    case AppPage.profiles:
      return s.t('Profiles', '配置');
    case AppPage.logs:
      return s.t('Logs', '日志');
    case AppPage.connections:
      return s.t('Connections', '连接');
    case AppPage.rules:
      return s.t('Rules', '规则');
    case AppPage.settings:
    case AppPage.core:
      return s.t('More', '更多');
  }
}

/// Phone navigation follows Clash Meta for Android: a single hub screen whose
/// cards disclose progressively (Proxies / Connections / Rules only appear while
/// the core is running) instead of a fixed tab bar listing every destination.
class _MobileRoot extends StatefulWidget {
  const _MobileRoot({required this.app, required this.toast});

  final AppState app;
  final String toast;

  @override
  State<_MobileRoot> createState() => _MobileRootState();
}

class _MobileRootState extends State<_MobileRoot> {
  bool _atHub = true;
  AppPage? _lastPage;

  @override
  void initState() {
    super.initState();
    _lastPage = widget.app.page;
    widget.app.addListener(_sync);
  }

  @override
  void didUpdateWidget(covariant _MobileRoot oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.app != widget.app) {
      oldWidget.app.removeListener(_sync);
      widget.app.addListener(_sync);
      _lastPage = widget.app.page;
    }
  }

  @override
  void dispose() {
    widget.app.removeListener(_sync);
    super.dispose();
  }

  /// Navigation that did not come from the hub (tray, deep link, restored
  /// session) still has to leave the hub, so page changes are observed here
  /// rather than only in [_open].
  void _sync() {
    final page = widget.app.page;
    if (page == _lastPage) return;
    _lastPage = page;
    if (_atHub && mounted) setState(() => _atHub = false);
  }

  void _open(AppPage page) {
    _lastPage = page;
    unawaited(widget.app.selectPage(page));
    if (mounted) setState(() => _atHub = false);
  }

  void _back() {
    if (mounted) setState(() => _atHub = true);
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (_atHub) {
          unawaited(widget.app.vpn.moveTaskToBack());
        } else {
          setState(() => _atHub = true);
        }
      },
      child: _atHub
          ? _MobileHub(app: widget.app, toast: widget.toast, onOpen: _open)
          : _MobileShell(app: widget.app, toast: widget.toast, onBack: _back),
    );
  }
}

class _MobileHub extends StatelessWidget {
  const _MobileHub({
    required this.app,
    required this.toast,
    required this.onOpen,
  });

  final AppState app;
  final String toast;
  final void Function(AppPage page) onOpen;

  @override
  Widget build(BuildContext context) {
    final s = S(app.zh);
    final tokens = CmTokens.of(context);
    final running = app.connected;
    final mode = (app.settings['mode'] ?? 'rule').toString();
    final profile = app.activeProfileName;
    final gutter = CmTheme.gutter(MediaQuery.sizeOf(context).width);

    return Scaffold(
      backgroundColor: tokens.bgCanvas,
      body: SafeArea(
        bottom: false,
        child: Column(
          children: [
            if (_showCoreError(app))
              _ErrorBanner(key: const ValueKey('error-banner'), app: app),
            Expanded(
              child: Stack(
                children: [
                  Positioned.fill(
                    child: SingleChildScrollView(
                      padding: EdgeInsets.fromLTRB(
                        gutter,
                        4,
                        gutter,
                        cmMobileScrollBottom(context, 24),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: 12),
                            child: Row(
                              children: [
                                const CmBrandMark(size: 28),
                                const SizedBox(width: 12),
                                Flexible(
                                  child: FittedBox(
                                    fit: BoxFit.scaleDown,
                                    alignment: Alignment.centerLeft,
                                    child: Text(
                                      'ModernSparkle',
                                      style: Theme.of(context)
                                          .textTheme
                                          .headlineSmall,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                          _HubStatusCard(
                            key: const ValueKey('hub-status'),
                            app: app,
                            running: running,
                          ),
                          const SizedBox(height: 10),
                          if (running) ...[
                            _HubCard(
                              key: const ValueKey('hub-proxies'),
                              icon: Icons.hub_outlined,
                              title: s.t('Proxies', '代理'),
                              subtitle: s.displayChoice(mode),
                              onTap: () => onOpen(AppPage.proxies),
                            ),
                            const SizedBox(height: 10),
                          ],
                          _HubCard(
                            key: const ValueKey('hub-profiles'),
                            icon: Icons.folder_copy_outlined,
                            title: s.t('Profiles', '配置'),
                            subtitle: profile.isEmpty
                                ? s.t('Not selected', '未选择')
                                : profile,
                            onTap: () => onOpen(AppPage.profiles),
                          ),
                          const SizedBox(height: 14),
                          if (running) ...[
                            _HubLabel(
                              key: const ValueKey('hub-connections'),
                              icon: Icons.cable,
                              text: s.t('Connections', '连接'),
                              onTap: () => onOpen(AppPage.connections),
                            ),
                            _HubLabel(
                              key: const ValueKey('hub-rules'),
                              icon: Icons.rule,
                              text: s.t('Rules', '规则'),
                              onTap: () => onOpen(AppPage.rules),
                            ),
                          ],
                          _HubLabel(
                            key: const ValueKey('hub-logs'),
                            icon: Icons.article_outlined,
                            text: s.t('Logs', '日志'),
                            onTap: () => onOpen(AppPage.logs),
                          ),
                          _HubLabel(
                            key: const ValueKey('hub-general'),
                            icon: Icons.dashboard_outlined,
                            text: s.t('General', '常规'),
                            onTap: () => onOpen(AppPage.general),
                          ),
                          _HubLabel(
                            key: const ValueKey('hub-settings'),
                            icon: Icons.tune,
                            text: s.t('Settings', '设置'),
                            onTap: () => onOpen(AppPage.settings),
                          ),
                          _HubLabel(
                            key: const ValueKey('hub-core'),
                            icon: Icons.memory,
                            text: s.t('Core', '内核'),
                            onTap: () => onOpen(AppPage.core),
                          ),
                        ],
                      ),
                    ),
                  ),
                  if (toast.isNotEmpty) _ToastPill(message: toast),
                ],
              ),
            ),
            if (app.isAndroid) _AndroidThumbDock(app: app),
          ],
        ),
      ),
    );
  }
}

class _HubStatusCard extends StatelessWidget {
  const _HubStatusCard({super.key, required this.app, required this.running});

  final AppState app;
  final bool running;

  @override
  Widget build(BuildContext context) {
    final s = S(app.zh);
    final tokens = CmTokens.of(context);
    final android = app.isAndroid;
    final radius = BorderRadius.circular(CmTheme.panelRadius);
    // CMFA status card: primary when running, flat grey when stopped.
    final stoppedColor = tokens.isDark
        ? tokens.bgSurface
        : const Color(0xFF808080);
    final stoppedInk = tokens.isDark ? tokens.inkPrimary : Colors.white;
    final background = running ? tokens.accentSignal : stoppedColor;
    final foreground = running ? tokens.inkOnAccent : stoppedInk;
    final statusLabel = running ? s.t('Running', '运行中') : s.t('Stopped', '已停止');
    final statusHint = running
        ? null
        : android
        ? s.t('Tap to start', '点击启动')
        : s.t('Open General to start', '到常规页启动');
    final semanticsLabel = statusHint == null
        ? statusLabel
        : '$statusLabel, $statusHint';

    return Semantics(
      button: true,
      enabled: !app.busy,
      label: semanticsLabel,
      selected: running,
      child: ExcludeSemantics(
        child: Material(
          color: background,
          borderRadius: radius,
          child: InkWell(
            borderRadius: radius,
            onTap: app.busy
                ? null
                : () {
                    if (android) {
                      unawaited(app.toggleAndroidVpn());
                    } else {
                      unawaited(app.selectPage(AppPage.general));
                    }
                  },
            child: Container(
              padding: const EdgeInsets.fromLTRB(18, 16, 18, 16),
              child: Row(
                children: [
                  Icon(
                    running ? Icons.check_circle_outline : Icons.not_interested,
                    size: 28,
                    color: foreground,
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          running
                              ? s.t('Running', '运行中')
                              : s.t('Stopped', '已停止'),
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w600,
                            color: foreground,
                          ),
                        ),
                        const SizedBox(height: 3),
                        ValueListenableBuilder<(int up, int down, int elapsed)>(
                          valueListenable: app.rates,
                          builder: (_, rate, _) {
                            if (!running) {
                              return Text(
                                android
                                    ? s.t('Tap to start', '点击启动')
                                    : s.t('Open General to start', '到常规页启动'),
                                style: TextStyle(
                                  fontSize: 12,
                                  color: foreground.withValues(alpha: 0.8),
                                ),
                              );
                            }
                            final up = formatRateParts(rate.$1);
                            final down = formatRateParts(rate.$2);
                            return Text(
                              '↑ ${up.$1}${up.$2}   ↓ ${down.$1}${down.$2}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: CmTheme.tabular(
                                TextStyle(fontSize: 12.5, color: foreground),
                              ),
                            );
                          },
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _HubCard extends StatelessWidget {
  const _HubCard({
    super.key,
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.onTap,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final tokens = CmTokens.of(context);
    final radius = BorderRadius.circular(CmTheme.panelRadius);

    return Semantics(
      button: true,
      label: '$title, $subtitle',
      child: ExcludeSemantics(
        child: Material(
          color: tokens.bgSurface,
          borderRadius: radius,
          child: InkWell(
            borderRadius: radius,
            onTap: onTap,
            child: Container(
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
              decoration: BoxDecoration(
                borderRadius: radius,
                border: Border.all(color: tokens.border),
              ),
              child: Row(
                children: [
                  Container(
                    width: 40,
                    height: 40,
                    decoration: BoxDecoration(
                      color: tokens.accentContainer,
                      borderRadius: BorderRadius.circular(CmTheme.iconRadius),
                    ),
                    child: Icon(
                      icon,
                      size: 20,
                      color: tokens.onAccentContainer,
                    ),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          title,
                          style: const TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          subtitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12,
                            color: tokens.inkMuted,
                          ),
                        ),
                      ],
                    ),
                  ),
                  Icon(Icons.chevron_right, size: 20, color: tokens.inkMuted),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _HubLabel extends StatelessWidget {
  const _HubLabel({
    super.key,
    required this.icon,
    required this.text,
    required this.onTap,
  });

  final IconData icon;
  final String text;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final tokens = CmTokens.of(context);

    return Material(
      type: MaterialType.transparency,
      child: InkWell(
        borderRadius: BorderRadius.circular(CmTheme.controlRadius),
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 48),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            child: Row(
              children: [
                Icon(icon, size: 20, color: tokens.inkMuted),
                const SizedBox(width: 14),
                Expanded(
                  child: Text(text, style: const TextStyle(fontSize: 15)),
                ),
                Icon(Icons.chevron_right, size: 18, color: tokens.inkMuted),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _MobileTopBar extends StatelessWidget {
  const _MobileTopBar({
    required this.app,
    required this.title,
    required this.onBack,
  });

  final AppState app;
  final String title;
  final VoidCallback onBack;

  @override
  Widget build(BuildContext context) {
    final s = S(app.zh);
    final tokens = CmTokens.of(context);

    final width = MediaQuery.sizeOf(context).width;
    final showTopRates = !app.isAndroid || width >= 420;

    return Container(
      color: tokens.bgRail,
      padding: const EdgeInsets.fromLTRB(4, 6, 12, 6),
      child: Row(
        children: [
          IconButton(
            key: const ValueKey('mobile-back'),
            onPressed: onBack,
            tooltip: s.t('Back', '返回'),
            icon: Icon(Icons.arrow_back, size: 20, color: tokens.inkPrimary),
            visualDensity: VisualDensity.compact,
          ),
          Expanded(
            child: Text(
              title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
            ),
          ),
          if (showTopRates)
            ValueListenableBuilder<(int up, int down, int elapsed)>(
              valueListenable: app.rates,
              builder: (_, rate, _) {
                final up = formatRateParts(rate.$1);
                final down = formatRateParts(rate.$2);
                return Flexible(
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerRight,
                    child: Text(
                      '↑ ${up.$1}${up.$2}  ↓ ${down.$1}${down.$2}',
                      maxLines: 1,
                      style: CmTheme.tabular(
                        TextStyle(fontSize: 11.5, color: tokens.inkMuted),
                      ),
                    ),
                  ),
                );
              },
            ),
          if (app.isAndroid) ...[
            const SizedBox(width: 6),
            Flexible(
              child: Align(
                alignment: Alignment.centerRight,
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Material(
                    type: MaterialType.transparency,
                    child: InkWell(
                      onTap: app.busy
                          ? null
                          : () => unawaited(app.toggleAndroidVpn()),
                      borderRadius: BorderRadius.circular(
                        CmTheme.controlRadius,
                      ),
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(
                          minWidth: 48,
                          minHeight: 48,
                        ),
                        child: Center(
                          child: CmPillBadge(
                            label: app.vpnActive
                                ? s.t('VPN ON', 'VPN 开')
                                : s.t('VPN OFF', 'VPN 关'),
                            color: app.vpnActive
                                ? tokens.accentSignal
                                : tokens.inkMuted,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _AndroidThumbDock extends StatelessWidget {
  const _AndroidThumbDock({required this.app, this.onHome});

  final AppState app;
  final VoidCallback? onHome;

  @override
  Widget build(BuildContext context) {
    final s = S(app.zh);
    final tokens = CmTokens.of(context);
    final mode = (app.settings['mode'] ?? 'rule').toString();
    final picked = app.primarySelectedProxy;
    final bottomPad = MediaQuery.paddingOf(context).bottom;

    final dockScale = MediaQuery.textScalerOf(context).clamp(maxScaleFactor: 1.3);

    return MediaQuery(
      data: MediaQuery.of(context).copyWith(textScaler: dockScale),
      child: Container(
        decoration: BoxDecoration(
          color: tokens.bgSurface,
          border: Border(top: BorderSide(color: tokens.border)),
          boxShadow: tokens.surfaceShadows,
        ),
        padding: EdgeInsets.fromLTRB(8, 6, 8, 6 + bottomPad),
        child: Row(
          children: [
            if (onHome != null) ...[
              Semantics(
                button: true,
                label: s.t('Home', '主页'),
                child: IconButton(
                  key: const ValueKey('thumb-dock-home'),
                  tooltip: s.t('Home', '主页'),
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints(
                    minWidth: 48,
                    minHeight: 48,
                  ),
                  icon: Icon(Icons.home_outlined, color: tokens.inkPrimary),
                  onPressed: onHome,
                ),
              ),
              const SizedBox(width: 4),
            ],
            Material(
              color: app.vpnActive ? tokens.accentSignal : tokens.secondary,
              borderRadius: BorderRadius.circular(CmTheme.controlRadius),
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                key: const ValueKey('thumb-dock-vpn'),
                onTap: app.busy
                    ? null
                    : () => unawaited(app.toggleAndroidVpn()),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(
                    minWidth: 56,
                    minHeight: 48,
                  ),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          app.vpnActive
                              ? Icons.power_settings_new
                              : Icons.play_arrow,
                          size: 18,
                          color: app.vpnActive
                              ? tokens.inkOnAccent
                              : tokens.inkPrimary,
                        ),
                        const SizedBox(width: 3),
                        Text(
                          app.vpnActive ? s.t('ON', '已开') : s.t('OFF', '已关'),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: app.vpnActive
                                ? tokens.inkOnAccent
                                : tokens.inkPrimary,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 6),
            Material(
              color: tokens.secondaryVariant,
              borderRadius: BorderRadius.circular(CmTheme.controlRadius),
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                key: const ValueKey('thumb-dock-mode'),
                onTap: app.busy ? null : () => _cycleProxyMode(app),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(
                    minWidth: 48,
                    minHeight: 48,
                  ),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    child: Center(
                      child: Text(
                        s.optionLabel(mode),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w500,
                          color: tokens.inkPrimary,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 6),
            Expanded(
              child: Material(
                color: tokens.accentContainer,
                borderRadius: BorderRadius.circular(CmTheme.controlRadius),
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  key: const ValueKey('thumb-dock-node'),
                  onTap: () => unawaited(_showQuickNodeSheet(context, app)),
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(
                      minWidth: 48,
                      minHeight: 48,
                    ),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      child: Row(
                        children: [
                          Icon(
                            Icons.hub_outlined,
                            size: 16,
                            color: tokens.onAccentContainer,
                          ),
                          const SizedBox(width: 4),
                          Expanded(
                            child: Text(
                              picked?.node ?? s.t('Proxies', '代理'),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                                color: tokens.onAccentContainer,
                              ),
                            ),
                          ),
                          Icon(
                            Icons.expand_less,
                            size: 18,
                            color: tokens.onAccentContainer,
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

Future<void> _showQuickNodeSheet(BuildContext context, AppState app) async {
  final s = S(app.zh);
  final picked = app.primarySelectedProxy;
  if (picked == null) {
    await app.selectPage(AppPage.proxies);
    return;
  }
  final groupData = app.groups[picked.group];
  if (groupData is! Map || groupData['all'] is! List) {
    await app.selectPage(AppPage.proxies);
    return;
  }
  final allNodes = (groupData['all'] as List).map((e) => e.toString()).toList();
  final searchCtrl = TextEditingController();
  try {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.55,
        minChildSize: 0.35,
        maxChildSize: 0.85,
        builder: (_, scrollCtrl) => StatefulBuilder(
          builder: (sheetCtx, setSheet) {
            final tokens = CmTokens.of(sheetCtx);
            final q = searchCtrl.text.trim().toLowerCase();
            final nodes = q.isEmpty
                ? allNodes
                : allNodes.where((n) => n.toLowerCase().contains(q)).toList();
            final current = (app.groups[picked.group]?['now'] ?? picked.node)
                .toString();
            return Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 8, 8),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          picked.group,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      IconButton(
                        tooltip: s.t('Test latency', '测试延迟'),
                        constraints: const BoxConstraints(
                          minWidth: 48,
                          minHeight: 48,
                        ),
                        icon: Icon(Icons.speed, color: tokens.accentSignal),
                        onPressed: () async {
                          await app.testGroupDelay(picked.group, allNodes);
                          if (sheetCtx.mounted) setSheet(() {});
                        },
                      ),
                      IconButton(
                        tooltip: s.t('Open full page', '打开完整页面'),
                        constraints: const BoxConstraints(
                          minWidth: 48,
                          minHeight: 48,
                        ),
                        icon: const Icon(Icons.open_in_new),
                        onPressed: () {
                          Navigator.pop(sheetCtx);
                          unawaited(app.selectPage(AppPage.proxies));
                        },
                      ),
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  child: CmSearchField(
                    controller: searchCtrl,
                    hint: s.t('Search nodes', '筛选节点'),
                    height: 44,
                    onChanged: (_) => setSheet(() {}),
                  ),
                ),
                const SizedBox(height: 8),
                Expanded(
                  child: ListView.builder(
                    controller: scrollCtrl,
                    itemCount: nodes.length,
                    itemBuilder: (_, i) {
                      final name = nodes[i];
                      final h = app.groups[name]?['history'] as List? ?? const [];
                      final delay = h.isEmpty
                          ? 0
                          : ((h.last['delay'] as num?)?.toInt() ?? 0);
                      final selected = name == current;
                      final delayColor = delay == 0
                          ? tokens.inkMuted
                          : delay < 250
                          ? tokens.accentSignal
                          : delay < 600
                          ? tokens.caution
                          : tokens.error;
                      return ListTile(
                        minTileHeight: 48,
                        selected: selected,
                        title: Text(
                          name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        trailing: Text(
                          delay > 0
                              ? '$delay ms'
                              : (h.isNotEmpty
                                    ? s.t('Timeout', '超时')
                                    : '-'),
                          style: CmTheme.tabular(
                            TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w500,
                              color: delayColor,
                            ),
                          ),
                        ),
                        onTap: () {
                          unawaited(app.selectProxy(picked.group, name));
                          Navigator.pop(sheetCtx);
                        },
                      );
                    },
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  } finally {
    searchCtrl.dispose();
  }
}
