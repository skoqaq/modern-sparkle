import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:clashmodern/main.dart';
import 'package:clashmodern/src/core/app_state.dart';
import 'package:clashmodern/src/core/core_client.dart';
import 'package:clashmodern/src/core/models.dart';
import 'package:clashmodern/src/core/platform_shell.dart';
import 'package:clashmodern/src/core/vpn_channel.dart';
import 'package:clashmodern/src/theme/theme.dart';

/// Configurable in-memory [CoreClient]. `empty` produces empty catalogs and
/// no live data (empty-state tests); `failMethods` throws on the listed RPC
/// methods (disconnected/error tests).
class MockCoreClient implements CoreClient {
  MockCoreClient({
    this.empty = false,
    this.failMethods = const {},
    this.proxyStatus = false,
    Json? state,
    Json? proxies,
  }) : stateOverride = state,
       proxiesOverride = proxies {
    _state = stateOverride ?? stateFixture(empty: empty);
    _proxies =
        proxiesOverride ??
        (empty ? {'proxies': <String, dynamic>{}} : proxiesFixture());
  }

  final bool empty;
  final Set<String> failMethods;
  final Object proxyStatus;
  final Json? stateOverride;
  final Json? proxiesOverride;

  final StreamController<Json> _events = StreamController<Json>.broadcast();
  final List<String> calls = <String>[];
  final Set<String> _addedRules = <String>{};
  late Json _state;
  late Json _proxies;
  bool _open = false;

  @override
  Stream<Json> get events => _events.stream;

  @override
  bool get isOpen => _open;

  void emitEvent(Json event) => _events.add(event);

  @override
  Future<void> open({
    required String homeDir,
    required String legacyDir,
    required String coreBin,
    required String platformMode,
  }) async {
    _open = true;
  }

  @override
  Future<void> close() async {
    _open = false;
  }

  @override
  Future<void> trimMemory() async {}

  @override
  Future<dynamic> call(String method, [Json args = const {}]) async {
    calls.add(method);
    if (failMethods.contains(method)) {
      throw CoreRpcException('engine unreachable', method);
    }
    switch (method) {
      case 'preferences-schema':
        return schemaFixture();
      case 'state':
        return _state;
      case 'setting':
        final key = args['key']?.toString();
        if (key != null && key.isNotEmpty) {
          _state = <String, dynamic>{
            ..._state,
            'settings': <String, dynamic>{
              ...(_state['settings'] as Json),
              key: args['value'],
            },
          };
        }
        return <String, dynamic>{};
      case 'traffic-totals':
        return empty
            ? {'uploadTotal': 0, 'downloadTotal': 0}
            : {'uploadTotal': 1048576, 'downloadTotal': 10485760};
      case 'connection-list':
        return empty ? connectionsFixture(count: 0) : connectionsFixture();
      case 'logs':
        return empty ? <String>[] : <String>[logLineFixture(0)];
      case 'proxies':
        return _proxies;
      case 'choice':
        final proxies = Map<String, dynamic>.from(_proxies['proxies'] as Map);
        final group = Map<String, dynamic>.from(
          proxies[args['group']] as Map? ?? const {},
        );
        group['now'] = args['choice'];
        proxies[args['group']] = group;
        _proxies = {'proxies': proxies};
        return <String, dynamic>{};
      case 'select':
        final files = (_state['catalog'] as Json)['files'] as List;
        final index = files.indexWhere((f) => f['time'] == args['id']);
        _state = <String, dynamic>{
          ..._state,
          'catalog': <String, dynamic>{
            ...(_state['catalog'] as Json),
            'index': index,
          },
        };
        return <String, dynamic>{};
      case 'profile-times':
        return empty
            ? <String, dynamic>{}
            : <String, dynamic>{'p1': 1764000000, 'p2': 1763500000};
      case 'rules':
        return empty ? {'rules': <dynamic>[]} : rulesFixture();
      case 'rule-providers':
        return empty
            ? {'providers': <String, dynamic>{}}
            : {
                'providers': <String, dynamic>{
                  'adblock-mrs': <String, dynamic>{
                    'behavior': 'domain',
                    'ruleCount': 48210,
                    'updatedAt': '2026-12-01T00:00:00Z',
                    'name': 'adblock-mrs',
                    'vehicleType': 'HTTP',
                  },
                  'private': <String, dynamic>{
                    'behavior': 'ipcidr',
                    'ruleCount': 21,
                    'updatedAt': '2026-11-20T00:00:00Z',
                    'name': 'private',
                    'vehicleType': 'File',
                  },
                },
              };
      case 'profile-info':
        return <String, dynamic>{
          'url': args['id'] == 'p2' ? '' : 'https://example.com/sub',
          'homeWeb': 'https://example.com',
          'name': args['id'] == 'p2' ? 'Local node list' : 'Home.yaml',
        };
      case 'profile-model':
        return <String, dynamic>{
          'revision': 'rev-1',
          'proxies': <dynamic>[],
          'proxy-groups': <dynamic>[],
          'rules': <dynamic>[],
        };
      case 'profile-add-rule':
        // Realistic semantics: a rule is only "added" the first time.
        return <String, dynamic>{
          'added': _addedRules.add((args['text'] ?? '').toString()),
        };
      case 'read':
        return 'proxies: []\n';
      case 'delay':
        return 118;
      case 'group-delay':
        return <String, dynamic>{'HK-Premium': 118, 'JP-01': 145};
      case 'proxy-status':
        return proxyStatus;
      case 'service-status':
        return false;
      case 'subconverter-status':
        return <String, dynamic>{
          'running': false,
          'available': true,
          'url': 'http://127.0.0.1:25500',
        };
      case 'link-default-profiles':
        _state = <String, dynamic>{
          ..._state,
          'profilesLinked': true,
          'profilesLinkPrompt': false,
          'legacyProfiles': null,
        };
        return <String, dynamic>{'merged': 1};
      case 'dismiss-profiles-link':
        _state = <String, dynamic>{..._state, 'profilesLinkPrompt': false};
        return null;
      case 'renew-secret':
        final settings = Map<String, dynamic>.from(_state['settings'] as Json);
        settings['coreSecret'] = 'renewed-secret';
        _state = <String, dynamic>{..._state, 'settings': settings};
        return 'renewed-secret';
      case 'android-render-runtime':
        final secret = ((_state['settings'] as Json)['coreSecret'] ?? '')
            .toString();
        return <String, dynamic>{
          'yaml': 'mixed-port: 0\nmode: rule\n',
          'coreSecret': secret,
        };
      case 'android-vpn-state':
        return null;
      case 'backup-keygen':
        return <String, dynamic>{
          'public_key': 'age1pq1testpublickey000000000000000000000000000000000',
          'secret_key':
              'AGE-SECRET-KEY-PQ-1TESTPRIVATEKEY00000000000000000000000000',
        };
      default:
        return <String, dynamic>{};
    }
  }
}

Json stateFixture({bool empty = false}) => <String, dynamic>{
  'connected': true,
  'error': '',
  'version': <String, dynamic>{'version': 'v1.19.34', 'meta': true},
  'home': 'C:/clashmodern-test/home',
  'settings': <String, dynamic>{
    'language': 'en',
    'mode': 'rule',
    'theme': 'light',
    'systemTheme': false,
    'mixed-port': 7890,
    'log-level': 'info',
    'ipv6': false,
    'allow-lan': false,
    'mixinEnabled': false,
    'autoLaunch': false,
    'runTimeFormat': 'hh : mm : ss',
    'editor': 'CFW',
    'trayProxiesStyle': 'hidden',
    'connectionOrder': 'Time',
    'coreMemLimitMb': 64,
  },
  'catalog': empty
      ? <String, dynamic>{'index': -1, 'files': <dynamic>[]}
      : <String, dynamic>{
          'index': 0,
          'files': <dynamic>[
            <String, dynamic>{
              'time': 'p1',
              'name': 'Home.yaml',
              'size': 18432,
              'url': 'https://example.com/sub',
            },
            <String, dynamic>{
              'time': 'p2',
              'name': 'Local node list',
              'size': 4096,
              'url': '',
            },
          ],
        },
  'subconverter': <String, dynamic>{
    'running': false,
    'available': true,
    'url': 'http://127.0.0.1:25500',
  },
};

List<Json> schemaFixture() => <Json>[
  <String, dynamic>{
    'en': 'General',
    'zh': '常规',
    'items': <dynamic>[
      <String, dynamic>{
        'key': 'editor',
        'en': 'Settings Editor',
        'zh': '配置编辑器',
        'type': 'choice',
        'default': 'CFW',
        'options': ['CFW', 'Visual Studio Code', 'Custom'],
        'platform': 'desktop',
      },
      <String, dynamic>{
        'key': 'editorCustomCommand',
        'en': 'Custom Editor Command',
        'zh': '自定义编辑器命令',
        'type': 'text',
        'default': '',
        'when': 'editor=Custom',
        'platform': 'desktop',
      },
      <String, dynamic>{
        'key': 'showNotifications',
        'en': 'Notifications',
        'zh': '通知',
        'type': 'switch',
        'default': true,
        'platform': 'desktop',
      },
      <String, dynamic>{
        'key': 'randomMixedPort',
        'en': 'Random Mixed Port',
        'zh': '随机混合端口',
        'type': 'switch',
        'default': false,
      },
      <String, dynamic>{
        'key': 'gui-logs',
        'en': 'GUI Log Folder',
        'zh': '图形日志目录',
        'type': 'action',
        'platform': 'desktop',
      },
    ],
  },
  <String, dynamic>{
    'en': 'Appearance',
    'zh': '外观',
    'items': <dynamic>[
      <String, dynamic>{
        'key': 'theme',
        'en': 'Theme',
        'zh': '主题',
        'type': 'choice',
        'default': 'light',
        'options': ['light', 'dark'],
        'when': 'systemTheme=false',
      },
      <String, dynamic>{
        'key': 'systemTheme',
        'en': 'Follow System Theme',
        'zh': '跟随系统主题',
        'type': 'switch',
        'default': false,
      },
      <String, dynamic>{
        'key': 'fontFamily',
        'en': 'Font Family',
        'zh': '字体',
        'type': 'text',
        'default': '',
      },
      <String, dynamic>{
        'key': 'editorFontSize',
        'en': 'Editor Font Size',
        'zh': '编辑器字号',
        'type': 'number',
        'default': 13,
        'min': 10,
        'max': 24,
        'unit': 'px',
      },
    ],
  },
  <String, dynamic>{
    'en': 'Shortcuts',
    'zh': '快捷键',
    'platform': 'desktop',
    'items': <dynamic>[
      <String, dynamic>{
        'key': 'shortcutSystemProxy',
        'en': 'Toggle System Proxy',
        'zh': '切换系统代理',
        'type': 'shortcut',
        'platform': 'desktop',
      },
    ],
  },
  <String, dynamic>{
    'en': 'Mixin',
    'zh': '混合配置',
    'items': <dynamic>[
      <String, dynamic>{
        'key': 'mixin',
        'en': 'YAML',
        'zh': 'YAML',
        'type': 'document',
      },
      <String, dynamic>{
        'key': 'interfaceName',
        'en': 'Interface Name',
        'zh': '出站接口',
        'type': 'interface',
        'default': '',
        'platform': 'desktop',
      },
      <String, dynamic>{
        'key': 'trayOrders',
        'en': 'Enhanced Tray',
        'zh': '增强托盘',
        'type': 'order',
        'default': '',
        'platform': 'desktop',
      },
      <String, dynamic>{
        'key': 'iconDefault',
        'en': 'Default Icon Path',
        'zh': '默认图标路径',
        'type': 'file',
        'default': '',
        'platform': 'desktop',
      },
    ],
  },
  // Windows-only group: filtered out on Linux and Android.
  <String, dynamic>{
    'en': 'System Proxy',
    'zh': '系统代理',
    'platform': 'windows',
    'items': <dynamic>[
      <String, dynamic>{
        'key': 'systemProxyType',
        'en': 'Type',
        'zh': '类型',
        'type': 'choice',
        'default': 'HTTP',
        'options': ['HTTP', 'PAC'],
      },
    ],
  },
];

Json proxiesFixture() => <String, dynamic>{
  'proxies': <String, dynamic>{
    'GLOBAL': <String, dynamic>{
      'type': 'Selector',
      'now': 'HK-Premium',
      'all': ['HK-Premium', 'JP-01', 'DIRECT'],
      'history': <dynamic>[delayHistory(118)],
    },
    'Auto (url-test)': <String, dynamic>{
      'type': 'URLTest',
      'now': 'JP-01',
      'all': ['HK-Premium', 'JP-01'],
      'history': <dynamic>[delayHistory(120)],
    },
    'HK-Premium': <String, dynamic>{
      'type': 'Shadowsocks',
      'history': <dynamic>[delayHistory(118)],
    },
    'JP-01': <String, dynamic>{
      'type': 'Vmess',
      'history': <dynamic>[delayHistory(0)],
    },
    'DIRECT': <String, dynamic>{'type': 'Direct', 'history': <dynamic>[]},
  },
};

Json delayHistory(int delay) => <String, dynamic>{
  'time': '2026-12-12T00:00:00.000Z',
  'delay': delay,
};

Json rulesFixture() => <String, dynamic>{
  'rules': <dynamic>[
    <String, dynamic>{
      'type': 'DOMAIN-SUFFIX',
      'payload': 'google.com',
      'proxy': 'Auto (url-test)',
    },
    <String, dynamic>{
      'type': 'DOMAIN-KEYWORD',
      'payload': 'github',
      'proxy': 'HK-Premium',
    },
    <String, dynamic>{
      'type': 'IP-CIDR',
      'payload': '192.168.0.0/16',
      'proxy': 'DIRECT',
      'size': 65536,
    },
    <String, dynamic>{'type': 'GEOIP', 'payload': 'CN', 'proxy': 'DIRECT'},
    <String, dynamic>{
      'type': 'MATCH',
      'payload': '',
      'proxy': 'Auto (url-test)',
    },
  ],
};

Json connectionsFixture({int count = 3}) {
  final rows = <dynamic>[];
  for (var i = 0; i < count; i++) {
    rows.add(<String, dynamic>{
      'id': 'conn-$i',
      'metadata': <String, dynamic>{
        'host': 'example$i.com',
        'destinationIP': '93.184.216.34',
        'destinationPort': '443',
        'network': i.isEven ? 'tcp' : 'udp',
        'sourceIP': '192.168.1.10',
        'sourcePort': '${51000 + i}',
        'type': 'HTTP',
        'process': 'chrome.exe',
        'processPath': 'C:/Program Files/chrome.exe',
        'dnsMode': 'normal',
      },
      'upload': 1024 * (i + 1),
      'download': 52000 * (i + 1),
      'uploadSpeed': 1024 * (i + 1),
      'downloadSpeed': 8192 * (i + 1),
      'start': '2026-12-12T08:00:00Z',
      'chains': ['Auto (url-test)', 'HK-Premium'],
      'rule': 'DOMAIN-SUFFIX',
      'rulePayload': 'example$i.com',
    });
  }
  return <String, dynamic>{
    'count': count,
    'offset': 0,
    'uploadTotal': 1048576,
    'downloadTotal': 20971520,
    'connections': rows,
  };
}

String logLineFixture(int i) =>
    'time="2026-12-12T08:00:0$i.000Z" level=info '
    'msg="[TCP] connected --> example$i.com:443"';

/// Boots the full [ClashModernApp] against a [MockCoreClient] with a
/// no-op platform shell and neutral platform flags, so widget tests run
/// hermetically without plugins or the Rust DLL.
class Harness {
  Harness._(this.core, this.app, {this.rtl = false});

  final MockCoreClient core;
  final AppState app;
  final bool rtl;

  /// Root pumped by [boot]. RTL uses a test [MaterialApp] around [AppShell].
  Finder get goldenFinder =>
      rtl ? find.byType(MaterialApp) : find.byType(ClashModernApp);

  static Future<Harness> boot(
    WidgetTester tester, {
    Size size = const Size(850, 603),
    double dpr = 1.0,
    bool empty = false,
    Set<String> failMethods = const {},
    Json? state,
    Json? proxies,
    bool dark = false,
    bool android = false,
    double textScale = 1.0,
    bool rtl = false,
  }) async {
    tester.view.physicalSize = Size(size.width * dpr, size.height * dpr);
    tester.view.devicePixelRatio = dpr;
    if (textScale != 1.0) {
      tester.platformDispatcher.textScaleFactorTestValue = textScale;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    }
    addTearDown(tester.view.reset);

    final effectiveState = state ?? stateFixture(empty: empty);
    if (dark) {
      effectiveState['settings'] = <String, dynamic>{
        ...effectiveState['settings'] as Json,
        'theme': 'dark',
      };
    }

    final core = MockCoreClient(
      empty: empty,
      failMethods: failMethods,
      state: effectiveState,
      proxies: proxies,
    );
    var fakeSeconds = 0;
    final vpnChannel = VpnChannel(androidOverride: android);
    if (android) {
      // A phone harness pretends the VPN service is up so the Android
      // boot/rebind path and the not-responding banner behave like on a
      // device. Without a handler the channel throws MissingPluginException
      // and every snapshot reports inactive.
      const name = MethodChannel('clashmodern/vpn');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(name, (call) async {
            switch (call.method) {
              case 'getVpnState':
                return <String, dynamic>{
                  'active': true,
                  'controllerEndpoint': '127.0.0.1:19090',
                  'startedAt': 0,
                };
              case 'isRunning':
              case 'requestVpnPermission':
                return true;
            }
            return null;
          });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(name, null);
      });
    }
    final app = AppState(
      core: core,
      shell: NoopPlatformShell(desktopSemantics: !android),
      vpn: vpnChannel,
      cli: const CliOptions(homeDir: 'C:/clashmodern-test/home'),
      isAndroidOverride: android,
      isWindowsOverride: false,
      isLinuxOverride: false,
      nowOverride: () => DateTime.utc(
        2026,
        12,
        12,
        8,
        0,
        0,
      ).add(Duration(seconds: fakeSeconds++)),
    );
    await app.initialize();
    // Production ClashModernApp only advertises en/zh, so RTL coverage wraps
    // [AppShell] in a test MaterialApp. Do not change lib/ for this.
    final Widget root = rtl
        ? MaterialApp(
            debugShowCheckedModeBanner: false,
            locale: const Locale('ar'),
            supportedLocales: const [Locale('ar'), Locale('en')],
            localizationsDelegates: GlobalMaterialLocalizations.delegates,
            theme: CmTheme.build(dark: dark, android: android),
            home: AppShell(app: app),
          )
        : ClashModernApp(app: app, autoInitialize: false);
    await tester.pumpWidget(root);
    await tester.pumpAndSettle();

    addTearDown(app.dispose);
    return Harness._(core, app, rtl: rtl);
  }

  /// Advances the poll timer once and settles resulting frames.
  Future<void> tick(WidgetTester tester) async {
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
  }
}
