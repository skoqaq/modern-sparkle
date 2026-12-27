import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../core/app_state.dart';
import '../core/protocol.dart';
import '../i18n/strings.dart';

String extractHostFromAddr(String addr) {
  final trimmed = addr.trim();
  if (trimmed.isEmpty) return '';
  if (trimmed.startsWith('[')) {
    final end = trimmed.indexOf(']');
    return end > 1 ? trimmed.substring(1, end) : trimmed;
  }
  final firstColon = trimmed.indexOf(':');
  if (firstColon < 0) return trimmed;
  // Multiple colons without brackets => bare IPv6 literal.
  if (trimmed.indexOf(':', firstColon + 1) >= 0) return trimmed;
  return trimmed.substring(0, firstColon);
}

({String ruleType, String payload, bool isIp}) classifyRuleTarget(String host) {
  final clean = host.trim();
  final ip = InternetAddress.tryParse(clean);
  if (ip != null) {
    if (ip.type == InternetAddressType.IPv6) {
      return (ruleType: 'IP-CIDR6', payload: '$clean/128', isIp: true);
    }
    return (ruleType: 'IP-CIDR', payload: '$clean/32', isIp: true);
  }
  return (ruleType: 'DOMAIN', payload: clean, isIp: false);
}

String _domainSuffix(String host) {
  final clean = host.trim().toLowerCase();
  final parts = clean.split('.');
  if (parts.length <= 2) return clean;
  return '${parts[parts.length - 2]}.${parts.last}';
}

Future<void> showQuickRuleMenu(
  BuildContext context,
  AppState app, {
  Offset? globalPos,
  String? host,
  String? process,
  String? connId,
  List<String> chain = const [],
}) async {
  final s = S(app.zh);
  final cleanHost = (host ?? '').trim();
  final classified = cleanHost.isNotEmpty
      ? classifyRuleTarget(cleanHost)
      : null;
  final isDomain =
      classified != null && !classified.isIp && cleanHost.contains('.');
  final suffix = isDomain ? _domainSuffix(cleanHost) : '';
  final cleanProc = (process ?? '').trim();
  final targetGroup = chain.length > 1
      ? chain.last
      : (chain.isNotEmpty ? chain.first : '');
  final targets = <String>[
    'DIRECT',
    'REJECT',
    if (targetGroup.isNotEmpty &&
        targetGroup != 'DIRECT' &&
        targetGroup != 'REJECT')
      targetGroup,
  ];

  final options = <(String value, String label)>[];
  if (classified != null) {
    final ruleType = classified.ruleType;
    final payload = classified.payload;
    for (final policy in targets) {
      final rule = classified.isIp
          ? '$ruleType,$payload,$policy,no-resolve'
          : '$ruleType,$payload,$policy';
      options.add(('rule:$rule', '$ruleType -> $policy ($payload)'));
    }
    if (isDomain && suffix.isNotEmpty && suffix != cleanHost) {
      for (final policy in targets) {
        final rule = 'DOMAIN-SUFFIX,$suffix,$policy';
        options.add(('rule:$rule', 'DOMAIN-SUFFIX -> $policy ($suffix)'));
      }
    }
  }
  if (cleanProc.isNotEmpty) {
    for (final policy in targets.take(2)) {
      final rule = 'PROCESS-NAME,$cleanProc,$policy';
      options.add(('rule:$rule', 'PROCESS-NAME -> $policy ($cleanProc)'));
    }
  }
  if (cleanHost.isNotEmpty) {
    options.add(('copy:$cleanHost', s.t('Copy Host', '复制地址')));
  }
  if (connId != null && connId.isNotEmpty) {
    options.add(('close:$connId', s.t('Close Connection', '关闭连接')));
  }
  if (options.isEmpty) return;

  String? picked;
  if (globalPos != null && !app.isAndroid) {
    final overlay =
        Overlay.of(context).context.findRenderObject() as RenderBox?;
    if (overlay == null) return;
    picked = await showMenu<String>(
      context: context,
      position: RelativeRect.fromRect(
        Rect.fromLTWH(globalPos.dx, globalPos.dy, 1, 1),
        Offset.zero & overlay.size,
      ),
      items: [
        for (final opt in options)
          PopupMenuItem<String>(
            value: opt.$1,
            height: 34,
            child: Text(opt.$2, style: const TextStyle(fontSize: 13)),
          ),
      ],
    );
  } else {
    picked = await showModalBottomSheet<String>(
      context: context,
      builder: (ctx) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            for (final opt in options)
              ListTile(
                title: Text(opt.$2, style: const TextStyle(fontSize: 14)),
                onTap: () => Navigator.pop(ctx, opt.$1),
              ),
          ],
        ),
      ),
    );
  }

  if (picked == null) return;
  if (picked.startsWith('rule:')) {
    await app.addQuickRule(picked.substring(5));
  } else if (picked.startsWith('copy:')) {
    await Clipboard.setData(ClipboardData(text: picked.substring(5)));
    app.notify(s.t('Copied to clipboard', '已复制到剪贴板'));
  } else if (picked.startsWith('close:')) {
    await app.operate(() => app.core.closeConnection(id: picked!.substring(6)));
  }
}
