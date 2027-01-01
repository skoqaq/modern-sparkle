import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';

class AndroidVpnSnapshot {
  const AndroidVpnSnapshot({
    required this.active,
    required this.controllerEndpoint,
    required this.coreSecret,
    required this.startedAt,
    this.systemDns = const [],
    this.homeDir = '',
  });

  const AndroidVpnSnapshot.inactive()
    : active = false,
      controllerEndpoint = '',
      coreSecret = '',
      startedAt = 0,
      systemDns = const [],
      homeDir = '';

  final bool active;
  final String controllerEndpoint;
  final String coreSecret;
  final int startedAt;
  final List<String> systemDns;
  final String homeDir;

  factory AndroidVpnSnapshot.fromMap(Map<dynamic, dynamic> map) {
    final dnsRaw = map['systemDns'] ?? map['systemDnsServers'];
    final dns = dnsRaw is List
        ? dnsRaw.map((e) => e.toString()).where((e) => e.isNotEmpty).toList()
        : const <String>[];
    return AndroidVpnSnapshot(
      active: map['active'] == true || map['running'] == true,
      controllerEndpoint: (map['controllerEndpoint'] ?? '').toString(),
      coreSecret: (map['coreSecret'] ?? '').toString(),
      startedAt: (map['startedAt'] as num?)?.toInt() ?? 0,
      systemDns: dns,
      homeDir: (map['homeDir'] ?? '').toString(),
    );
  }
}

class VpnChannel {
  VpnChannel({MethodChannel? channel, bool? androidOverride})
    : _channel = channel ?? const MethodChannel('clashmodern/vpn'),
      _isAndroid = androidOverride ?? Platform.isAndroid;

  final MethodChannel _channel;
  final bool _isAndroid;

  bool get isSupported => _isAndroid;

  /// `true` granted, `false` denied, `null` cancelled (activity destroyed).
  Future<bool?> requestVpnPermission() async {
    if (!_isAndroid) return false;
    try {
      final res = await _channel.invokeMethod<dynamic>('requestVpnPermission');
      return res == true;
    } on PlatformException catch (e) {
      if (e.code == 'CANCELLED') return null;
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  Future<bool> isRunning() async {
    if (!_isAndroid) return false;
    try {
      final res = await _channel.invokeMethod<dynamic>('isRunning');
      return res == true;
    } on MissingPluginException {
      return false;
    }
  }

  Future<List<String>> getSystemDns() async {
    if (!_isAndroid) return const [];
    try {
      final res = await _channel.invokeMethod<dynamic>('getSystemDns');
      if (res is List) {
        return res.map((e) => e.toString()).where((e) => e.isNotEmpty).toList();
      }
      if (res is String && res.isNotEmpty) {
        final decoded = jsonDecode(res);
        if (decoded is List) {
          return decoded.map((e) => e.toString()).toList();
        }
      }
      return const [];
    } on MissingPluginException {
      return const [];
    }
  }

  Future<AndroidVpnSnapshot> getVpnState() async {
    if (!_isAndroid) return const AndroidVpnSnapshot.inactive();
    try {
      final res = await _channel.invokeMethod<dynamic>('getVpnState');
      if (res is Map) {
        return AndroidVpnSnapshot.fromMap(res);
      }
      if (res is String && res.isNotEmpty) {
        final decoded = jsonDecode(res);
        if (decoded is Map) {
          return AndroidVpnSnapshot.fromMap(decoded);
        }
      }
      return const AndroidVpnSnapshot.inactive();
    } on MissingPluginException {
      return const AndroidVpnSnapshot.inactive();
    }
  }

  /// Starts the VPN tunnel.
  ///
  /// Memory-limit contract on the Kotlin side (see ClashVpnService):
  /// `memLimitMb == 0` means UNLIMITED (MaxInt64), `memLimitMb < 0` means the
  /// 36 MiB default (`DEFAULT_MEM_LIMIT_MB`), and null is read as the default.
  /// Callers that mean "use the default" must pass null or a negative value —
  /// never 0, which the native layer interprets as unlimited.
  Future<AndroidVpnSnapshot> startVpn({
    required String runtimeYaml,
    required String homeDir,
    int? memLimitMb,
    List<String> dnsServers = const [],
    String? coreSecret,
    String? accessMode,
    List<String> accessPackages = const [],
    bool allowIpv6 = false,
    bool bypassPrivateNetwork = false,
    bool allowBypass = false,
    bool systemProxy = false,
    int mixedPort = 7890,
  }) async {
    if (!_isAndroid) return const AndroidVpnSnapshot.inactive();
    final res = await _channel.invokeMethod<dynamic>('startVpn', {
      'runtimeYaml': runtimeYaml,
      'homeDir': homeDir,
      // Normalize "not set" to the explicit <0 default convention.
      'memLimitMb': memLimitMb ?? -1,
      'dnsServers': dnsServers,
      if (coreSecret != null && coreSecret.isNotEmpty) 'coreSecret': coreSecret,
      if (accessMode != null && accessMode.isNotEmpty) 'accessMode': accessMode,
      if (accessMode != null &&
          accessMode.isNotEmpty &&
          accessPackages.isNotEmpty)
        'accessPackages': accessPackages,
      'allowIpv6': allowIpv6,
      'bypassPrivateNetwork': bypassPrivateNetwork,
      'allowBypass': allowBypass,
      'systemProxy': systemProxy,
      'mixedPort': mixedPort,
    });
    if (res is Map) return AndroidVpnSnapshot.fromMap(res);
    return getVpnState();
  }

  /// Installed launchable apps for the per-app access control picker
  /// (label + package name, sorted by label). Empty off Android.
  Future<List<Map<String, String>>> getInstalledApps() async {
    if (!_isAndroid) return const [];
    try {
      final res = await _channel.invokeMethod<dynamic>('getInstalledApps');
      final List raw;
      if (res is List) {
        raw = res;
      } else if (res is String && res.isNotEmpty) {
        final decoded = jsonDecode(res);
        raw = decoded is List ? decoded : const [];
      } else {
        return const [];
      }
      return raw
          .whereType<Map>()
          .map(
            (m) => {
              'label': (m['label'] ?? '').toString(),
              'package': (m['package'] ?? '').toString(),
            },
          )
          .where((m) => m['package']!.isNotEmpty)
          .toList();
    } on MissingPluginException {
      return const [];
    }
  }

  /// Dump of the device logcat filtered to the core/VPN tags
  /// (`logcat -d -s ClashModernCore ClashVpnService`). Empty off Android.
  Future<String> getLogcat() async {
    if (!_isAndroid) return '';
    try {
      final res = await _channel.invokeMethod<String>('getLogcat');
      return res ?? '';
    } on MissingPluginException {
      return '';
    }
  }

  /// Hand a backup archive to the system share sheet (Android). No-op
  /// elsewhere — desktop keeps the file in home/backups.
  Future<void> shareBackup(String path) async {
    if (!_isAndroid) return;
    try {
      await _channel.invokeMethod<dynamic>('shareBackup', {'path': path});
    } on MissingPluginException {
      // No-op when plugin absent
    }
  }

  Future<void> stopVpn() async {
    if (!_isAndroid) return;
    try {
      await _channel.invokeMethod<dynamic>('stopVpn');
    } on MissingPluginException {
      // No-op when plugin absent
    }
  }

  Future<void> moveTaskToBack() async {
    if (!_isAndroid) return;
    try {
      await _channel.invokeMethod<dynamic>('moveTaskToBack');
    } on MissingPluginException {
      // No-op when plugin absent
    }
  }
}
