import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../core/app_state.dart';
import '../core/models.dart';
import '../core/protocol.dart';
import '../i18n/strings.dart';
import '../theme/theme.dart';
import '../widgets/cm_widgets.dart';

const defaultTestScript = '''def main(ctx, metadata):
  ip = ctx.resolve_ip(metadata["host"])
  if ip == "":
    return "DIRECT"
  region = ctx.geoip(ip)
  if region == "CN":
    return "DIRECT"
  return "Proxy"''';

Future<Json?> showGeneralFieldsDialog(
  BuildContext context, {
  required String title,
  required Json initial,
  required S s,
  String? hint,
  Set<String> hidden = const {},
  Set<String> multiline = const {},
  String? Function(Json)? validate,
}) {
  final data = Json.from(initial);
  String? problem;
  return showDialog<Json>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, refresh) {
        final tokens = CmTokens.of(ctx);
        void save() {
          final error = validate?.call(data);
          if (error == null) {
            Navigator.pop(ctx, data);
          } else {
            refresh(() => problem = error);
          }
        }

        return AlertDialog(
          title: Text(title),
          content: SizedBox(
            width: cmDialogContentWidth(ctx, 380),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (final key in data.keys)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: TextFormField(
                        initialValue: (data[key] ?? '').toString(),
                        obscureText: hidden.contains(key),
                        minLines: multiline.contains(key) ? 2 : 1,
                        maxLines: multiline.contains(key) ? 4 : 1,
                        autofocus: key == data.keys.first,
                        decoration: InputDecoration(
                          labelText: key,
                          isDense: true,
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(
                              CmTheme.controlRadius,
                            ),
                          ),
                        ),
                        onChanged: (v) => data[key] = v,
                        onFieldSubmitted: multiline.contains(key)
                            ? null
                            : (_) => save(),
                      ),
                    ),
                  if (hint != null)
                    Text(
                      hint,
                      style: TextStyle(fontSize: 12.5, color: tokens.inkMuted),
                    ),
                  if (problem != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 6),
                      child: Text(
                        problem!,
                        style: TextStyle(fontSize: 12.5, color: tokens.error),
                      ),
                    ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text(s.t('Cancel', '取消')),
            ),
            CmActionButton(
              label: s.t('Save', '保存'),
              primary: true,
              onPressed: save,
            ),
          ],
        );
      },
    ),
  );
}

Future<String?> editDocumentContent(
  BuildContext context,
  AppState app, {
  required String title,
  required String content,
  required String ext,
  bool internalOnly = false,
}) async {
  final s = S(app.zh);
  final editor = app.settings['editor']?.toString();
  final fontSize = (app.settings['editorFontSize'] as num? ?? 13).toDouble();
  if (internalOnly || app.isAndroid || editor == null || editor == 'CFW') {
    return showCmPrompt(
      context,
      title: title,
      initial: content,
      saveLabel: s.t('Save', '保存'),
      cancelLabel: s.t('Cancel', '取消'),
      multiline: true,
      monospace: true,
      editorFontSize: fontSize,
    );
  }

  final home = app.state['home']?.toString() ?? '';
  if (home.isEmpty) {
    return showCmPrompt(
      context,
      title: title,
      initial: content,
      saveLabel: s.t('Save', '保存'),
      cancelLabel: s.t('Cancel', '取消'),
      multiline: true,
      monospace: true,
      editorFontSize: fontSize,
    );
  }

  final base = Directory('$home${Platform.pathSeparator}edits');
  await base.create(recursive: true);
  final work = await base.createTemp('edit-');
  try {
    final file = File('${work.path}${Platform.pathSeparator}config.$ext');
    await file.writeAsString(content);
    final custom = (app.settings['editorCustomCommand'] ?? '')
        .toString()
        .trim();
    if (editor == 'Custom' && custom.isEmpty) {
      throw StateError(
        s.t('Set the custom editor command first.', '请先设置自定义编辑器命令。'),
      );
    }
    final words = RegExp(r'''"([^"]+)"|'([^']+)'|([^\s]+)''')
        .allMatches(custom)
        .map((m) => m[1] ?? m[2] ?? m[3]!)
        .toList();
    String? codeExe;
    if (Platform.isWindows && editor == 'Visual Studio Code') {
      for (final root in [
        Platform.environment['LOCALAPPDATA'],
        Platform.environment['ProgramFiles'],
        Platform.environment['ProgramFiles(x86)'],
      ]) {
        if (root == null || root.isEmpty) continue;
        final c1 = File('$root\\Programs\\Microsoft VS Code\\Code.exe');
        final c2 = File('$root\\Microsoft VS Code\\Code.exe');
        if (c1.existsSync()) {
          codeExe = c1.path;
          break;
        }
        if (c2.existsSync()) {
          codeExe = c2.path;
          break;
        }
      }
    }
    final argv = editor == 'Visual Studio Code'
        ? [codeExe ?? 'code', '--wait', file.path]
        : [
            for (final w in words) w.replaceAll('{file}', file.path),
            if (!custom.contains('{file}')) file.path,
          ];
    final useShell = Platform.isWindows && argv.first == 'code';
    if (useShell && RegExp(r'[&|^%<>!"]').hasMatch(file.path)) {
      throw StateError(
        s.t(
          'Refused shell launch because the temporary path contains unsafe characters.',
          '临时文件路径包含不安全字符，已拒绝通过命令解释器启动编辑器。',
        ),
      );
    }
    final result = await Process.run(
      argv.first,
      argv.skip(1).toList(),
      runInShell: useShell,
    );
    if (result.exitCode != 0) {
      throw StateError(result.stderr.toString());
    }
    return file.readAsStringSync();
  } finally {
    await work.delete(recursive: true);
  }
}

Future<void> showPreviewConfigDialog(BuildContext context, AppState app) async {
  final text = await app.operate(() async => app.core.previewConfig());
  if (text == null || !context.mounted) return;
  final lines = text.split('\n');
  final keys = <(String, GlobalKey)>[];
  final sections = <(GlobalKey?, String)>[];
  final rx = RegExp(r'^([A-Za-z0-9_-]+):');
  var buf = StringBuffer();
  GlobalKey? currentKey;
  for (var i = 0; i < lines.length; i++) {
    final m = rx.firstMatch(lines[i]);
    if (m != null) {
      if (buf.isNotEmpty) {
        sections.add((currentKey, buf.toString()));
        buf = StringBuffer();
      }
      final gk = GlobalKey();
      keys.add((m.group(1)!, gk));
      currentKey = gk;
    } else if (buf.isNotEmpty) {
      buf.writeln();
    }
    buf.write(lines[i]);
  }
  if (buf.isNotEmpty) {
    sections.add((currentKey, buf.toString()));
  }
  final fontSize = (app.settings['editorFontSize'] as num? ?? 13).toDouble();
  final s = S(app.zh);

  await showDialog<void>(
    context: context,
    builder: (ctx) {
      final tokens = CmTokens.of(ctx);
      final screen = MediaQuery.sizeOf(ctx);
      final compact = screen.width < CmTheme.mobileBreakpoint;
      return CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.escape): () =>
              Navigator.pop(ctx),
        },
        child: Dialog(
          insetPadding: EdgeInsets.all(compact ? 12 : 24),
          child: SizedBox(
            width: compact
                ? screen.width - 24
                : (screen.width - 140).clamp(460.0, 1080.0),
            height: compact
                ? screen.height * 0.78
                : (screen.height - 100).clamp(320.0, 860.0),
            child: Column(
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 12,
                  ),
                  decoration: BoxDecoration(
                    border: Border(bottom: BorderSide(color: tokens.border)),
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          s.t('Runtime configuration', '内核生效配置预览'),
                          style: const TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      IconButton(
                        tooltip: s.t('Copy', '复制'),
                        icon: const Icon(Icons.content_copy, size: 18),
                        onPressed: () async {
                          await Clipboard.setData(ClipboardData(text: text));
                          app.notify(s.t('Copied to clipboard', '已复制到剪贴板'));
                        },
                      ),
                      IconButton(
                        tooltip: s.t('Close', '关闭'),
                        icon: const Icon(Icons.close, size: 18),
                        onPressed: () => Navigator.pop(ctx),
                      ),
                    ],
                  ),
                ),
                Expanded(
                  child: Stack(
                    children: [
                      Positioned.fill(
                        child: SingleChildScrollView(
                          padding: const EdgeInsets.fromLTRB(16, 12, 38, 16),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              for (final sec in sections)
                                SelectableText(
                                  sec.$2,
                                  key: sec.$1,
                                  style: TextStyle(
                                    fontFamily: 'monospace',
                                    fontSize: fontSize,
                                    height: 1.45,
                                    color: tokens.inkPrimary,
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ),
                      if (keys.isNotEmpty && !app.isAndroid)
                        CmSectionNavigator(
                          labels: keys.map((e) => e.$1).toList(),
                          expandedWidth: 140,
                          onSelected: (i) {
                            final target = keys[i].$2.currentContext;
                            if (target != null) {
                              Scrollable.ensureVisible(
                                target,
                                duration: const Duration(milliseconds: 140),
                              );
                            }
                          },
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    },
  );
}

Future<void> showDnsQueryDialog(BuildContext context, AppState app) async {
  final s = S(app.zh);
  var host = '';
  var type = 'A';
  var error = '';
  var working = false;
  Json result = {};

  const types = {
    1: 'A',
    2: 'NS',
    5: 'CNAME',
    6: 'SOA',
    12: 'PTR',
    15: 'MX',
    16: 'TXT',
    28: 'AAAA',
    33: 'SRV',
    64: 'SVCB',
    65: 'HTTPS',
  };
  const statuses = {
    0: 'NOERROR',
    1: 'FORMERR',
    2: 'SERVFAIL',
    3: 'NXDOMAIN',
    4: 'NOTIMP',
    5: 'REFUSED',
  };

  await showDialog<void>(
    context: context,
    builder: (_) => StatefulBuilder(
      builder: (ctx, refresh) {
        final tokens = CmTokens.of(ctx);
        final screen = MediaQuery.sizeOf(ctx);
        final compact = screen.width < CmTheme.mobileBreakpoint;

        Future<void> lookup() async {
          if (working) return;
          if (host.trim().isEmpty) {
            refresh(() {
              error = s.t('Please input domain', '请输入要解析的域名');
              result = {};
            });
            return;
          }
          refresh(() {
            working = true;
            error = '';
            result = {};
          });
          try {
            final res = await app.core.dnsQuery(
              name: host.trim(),
              key: type.trim().isEmpty ? 'A' : type.trim(),
            );
            if (ctx.mounted) {
              refresh(() => result = res);
            }
          } catch (e) {
            if (ctx.mounted) refresh(() => error = e.toString());
          } finally {
            if (ctx.mounted) refresh(() => working = false);
          }
        }

        return Dialog(
          insetPadding: EdgeInsets.all(compact ? 12 : 24),
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: compact ? screen.width - 24 : 640,
              maxHeight: screen.height * 0.80,
            ),
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          s.t('DNS Query', 'DNS 查询'),
                          style: const TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      IconButton(
                        icon: const Icon(Icons.close, size: 18),
                        onPressed: () => Navigator.pop(ctx),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: TextFormField(
                          autofocus: true,
                          decoration: InputDecoration(
                            isDense: true,
                            hintText: s.t('Host', '主机'),
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(
                                CmTheme.controlRadius,
                              ),
                            ),
                          ),
                          onChanged: (v) => host = v,
                          onFieldSubmitted: (_) => lookup(),
                        ),
                      ),
                      const SizedBox(width: 8),
                      SizedBox(
                        width: 76,
                        child: TextFormField(
                          initialValue: type,
                          decoration: InputDecoration(
                            isDense: true,
                            hintText: s.t('Type', '类型'),
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(
                                CmTheme.controlRadius,
                              ),
                            ),
                          ),
                          onChanged: (v) => type = v,
                          onFieldSubmitted: (_) => lookup(),
                        ),
                      ),
                      const SizedBox(width: 8),
                      CmActionButton(
                        label: working
                            ? s.t('Working…', '查询中…')
                            : s.t('Lookup', '查询'),
                        primary: true,
                        onPressed: working ? null : lookup,
                      ),
                    ],
                  ),
                  if (error.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 10),
                      child: SelectableText(
                        error,
                        style: TextStyle(fontSize: 13, color: tokens.error),
                      ),
                    ),
                  if (result.isNotEmpty)
                    Flexible(
                      child: SingleChildScrollView(
                        padding: const EdgeInsets.only(top: 12),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Wrap(
                              spacing: 8,
                              runSpacing: 8,
                              children: [
                                CmPillBadge(
                                  label:
                                      '${s.t('Server', '服务器')}: ${result['Server'] ?? '-'}',
                                ),
                                CmPillBadge(
                                  label:
                                      '${s.t('Status', '状态')}: ${statuses[result['Status']] ?? result['Status']}',
                                  color: result['Status'] == 0
                                      ? tokens.accentSignal
                                      : tokens.caution,
                                ),
                                CmPillBadge(
                                  label:
                                      '${s.t('Flags', '标志')}: ${[
                                        for (final f in ['TC', 'RD', 'RA', 'AD', 'CD'])
                                          if (result[f] == true) f,
                                      ].join(' ')}',
                                ),
                              ],
                            ),
                            for (final section in [
                              ('Answer', '应答'),
                              ('Authority', '权威记录'),
                              ('Additional', '附加记录'),
                            ])
                              if ((result[section.$1] as List?)?.isNotEmpty ==
                                  true) ...[
                                const SizedBox(height: 12),
                                Text(
                                  s.t(section.$1, section.$2),
                                  style: const TextStyle(
                                    fontSize: 13,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                const SizedBox(height: 6),
                                CmSurface(
                                  padding: const EdgeInsets.all(10),
                                  child: Table(
                                    columnWidths: const {
                                      0: FlexColumnWidth(2),
                                      1: IntrinsicColumnWidth(),
                                      2: IntrinsicColumnWidth(),
                                      3: FlexColumnWidth(2.4),
                                    },
                                    children: [
                                      for (final row
                                          in (result[section.$1] as List))
                                        TableRow(
                                          children: [
                                            Padding(
                                              padding: const EdgeInsets.only(
                                                right: 8,
                                                bottom: 4,
                                              ),
                                              child: SelectableText(
                                                (row['name'] ??
                                                        row['Name'] ??
                                                        '')
                                                    .toString(),
                                                style: const TextStyle(
                                                  fontFamily: 'monospace',
                                                  fontSize: 12.5,
                                                ),
                                              ),
                                            ),
                                            Padding(
                                              padding: const EdgeInsets.only(
                                                right: 8,
                                                bottom: 4,
                                              ),
                                              child: SelectableText(
                                                (row['TTL'] ?? '').toString(),
                                                style: CmTheme.tabular(
                                                  TextStyle(
                                                    fontSize: 12,
                                                    color: tokens.inkMuted,
                                                  ),
                                                ),
                                              ),
                                            ),
                                            Padding(
                                              padding: const EdgeInsets.only(
                                                right: 8,
                                                bottom: 4,
                                              ),
                                              child: SelectableText(
                                                (types[row['type'] ??
                                                            row['Qtype']] ??
                                                        row['type'] ??
                                                        row['Qtype'] ??
                                                        '')
                                                    .toString(),
                                                style: const TextStyle(
                                                  fontFamily: 'monospace',
                                                  fontSize: 12,
                                                ),
                                              ),
                                            ),
                                            Padding(
                                              padding: const EdgeInsets.only(
                                                bottom: 4,
                                              ),
                                              child: SelectableText(
                                                (row['data'] ?? '').toString(),
                                                style: const TextStyle(
                                                  fontFamily: 'monospace',
                                                  fontSize: 12.5,
                                                ),
                                              ),
                                            ),
                                          ],
                                        ),
                                    ],
                                  ),
                                ),
                              ],
                          ],
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        );
      },
    ),
  );
}

Future<void> showScriptTestDialog(BuildContext context, AppState app) async {
  final s = S(app.zh);
  final data = <String, dynamic>{
    'type': 2,
    'network': 0,
    'dnsMode': 'normal',
    'host': 'example.com',
    'sourceIP': '',
    'sourcePort': '',
    'destinationIP': '',
    'destinationPort': '',
    'processPath': '',
    'specialProxy': '',
  };
  var script =
      (app.settings['testScriptContent'] as String?) ?? defaultTestScript;
  var working = false;
  var result = '';
  var failed = false;
  List<String> scriptLogs = const [];
  final fontSize = (app.settings['editorFontSize'] as num? ?? 13).toDouble();

  await showDialog<void>(
    context: context,
    builder: (_) => StatefulBuilder(
      builder: (ctx, refresh) {
        final tokens = CmTokens.of(ctx);
        final screen = MediaQuery.sizeOf(ctx);
        final compact = screen.width < CmTheme.mobileBreakpoint;

        Future<void> run() async {
          if (working) return;
          refresh(() {
            working = true;
            result = '';
            scriptLogs = const [];
          });
          try {
            final res = await app.core.scriptTest(text: script, value: data);
            if (ctx.mounted) {
              refresh(() {
                failed = false;
                result = '${s.t('Result', '结果')}: ${res['result']}';
                scriptLogs = List<String>.from(
                  res['logs'] as List? ?? const [],
                );
              });
            }
          } catch (e) {
            if (ctx.mounted) {
              refresh(() {
                failed = true;
                result = '${s.t('Error', '错误')}: $e';
              });
            }
          } finally {
            if (ctx.mounted) refresh(() => working = false);
          }
        }

        return CallbackShortcuts(
          bindings: {
            const SingleActivator(LogicalKeyboardKey.escape): () =>
                Navigator.pop(ctx),
            const SingleActivator(LogicalKeyboardKey.keyS, control: true): run,
          },
          child: Dialog(
            insetPadding: EdgeInsets.all(compact ? 12 : 24),
            child: SizedBox(
              width: compact
                  ? screen.width - 24
                  : (screen.width - 140).clamp(480.0, 980.0),
              height: compact
                  ? screen.height * 0.84
                  : (screen.height - 100).clamp(380.0, 760.0),
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            s.t('Script Test (Starlark)', '脚本测试 (Starlark)'),
                            style: const TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        CmActionButton(
                          label: s.t('Docs', '文档'),
                          compact: true,
                          onPressed: () =>
                              app.operate(() => app.core.scriptDocs()),
                        ),
                        const SizedBox(width: 8),
                        CmActionButton(
                          label: working
                              ? s.t('Running…', '执行中…')
                              : s.t('Run', '测试'),
                          primary: true,
                          compact: true,
                          icon: Icons.play_arrow,
                          onPressed: working ? null : run,
                        ),
                        const SizedBox(width: 6),
                        IconButton(
                          icon: const Icon(Icons.close, size: 18),
                          onPressed: () => Navigator.pop(ctx),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 12,
                      runSpacing: 8,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        CmSegmentedSelect<int>(
                          value: data['type'] as int,
                          items: const [2, 3, 5, 8],
                          label: (v) => switch (v) {
                            2 => 'HTTP',
                            3 => 'CONNECT',
                            5 => 'SOCKS5',
                            _ => 'TUN',
                          },
                          onChanged: (v) => refresh(() => data['type'] = v),
                        ),
                        CmSegmentedSelect<int>(
                          value: data['network'] as int,
                          items: const [0, 1],
                          label: (v) => v == 0 ? 'TCP' : 'UDP',
                          onChanged: (v) => refresh(() => data['network'] = v),
                        ),
                        CmSegmentedSelect<String>(
                          value: data['dnsMode'] as String,
                          items: const ['normal', 'fake-ip', 'redir-host'],
                          label: (v) => v,
                          onChanged: (v) => refresh(() => data['dnsMode'] = v),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final f in [
                          ('Host', '主机', 'host'),
                          ('Destination IP', '目标 IP', 'destinationIP'),
                          ('Process Path', '进程路径', 'processPath'),
                        ])
                          SizedBox(
                            width: compact ? double.infinity : 200,
                            child: TextFormField(
                              initialValue: data[f.$3].toString(),
                              style: const TextStyle(fontSize: 12.5),
                              decoration: InputDecoration(
                                isDense: true,
                                labelText: s.t(f.$1, f.$2),
                                border: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(
                                    CmTheme.controlRadius,
                                  ),
                                ),
                              ),
                              onChanged: (v) => data[f.$3] = v,
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    Expanded(
                      child: TextFormField(
                        initialValue: script,
                        expands: true,
                        minLines: null,
                        maxLines: null,
                        textAlignVertical: TextAlignVertical.top,
                        style: TextStyle(
                          fontFamily: 'monospace',
                          fontSize: fontSize,
                          height: 1.45,
                        ),
                        decoration: InputDecoration(
                          filled: true,
                          fillColor: tokens.bgCanvas,
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(
                              CmTheme.controlRadius,
                            ),
                            borderSide: BorderSide(color: tokens.border),
                          ),
                        ),
                        onChanged: (v) => script = v,
                      ),
                    ),
                    if (result.isNotEmpty || scriptLogs.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      ConstrainedBox(
                        constraints: const BoxConstraints(maxHeight: 140),
                        child: CmSurface(
                          padding: const EdgeInsets.all(10),
                          borderColor: failed
                              ? tokens.error
                              : tokens.accentSignal,
                          child: SingleChildScrollView(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                if (result.isNotEmpty)
                                  SelectableText(
                                    result,
                                    style: TextStyle(
                                      fontFamily: 'monospace',
                                      fontSize: 13,
                                      color: failed
                                          ? tokens.error
                                          : tokens.accentSignal,
                                    ),
                                  ),
                                if (scriptLogs.isNotEmpty)
                                  SelectableText(
                                    scriptLogs.join('\n'),
                                    style: TextStyle(
                                      fontFamily: 'monospace',
                                      fontSize: 12,
                                      color: tokens.inkMuted,
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        );
      },
    ),
  );
  await app.syncState();
}

Future<void> showNetworkInterfacesDialog(
  BuildContext context,
  AppState app,
) async {
  final s = S(app.zh);
  final rows = await app.operate(() => app.core.networkInterfaces());
  if (rows == null || !context.mounted) return;
  var family = 'IPv4';

  await showDialog<void>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, refresh) {
        final tokens = CmTokens.of(ctx);
        final items = rows.where((r) => r['Family'] == family).toList();
        return CallbackShortcuts(
          bindings: {
            const SingleActivator(LogicalKeyboardKey.escape): () =>
                Navigator.pop(ctx),
          },
          child: Dialog(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 520, maxHeight: 460),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 12,
                    ),
                    decoration: BoxDecoration(
                      border: Border(bottom: BorderSide(color: tokens.border)),
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            s.t('Network Interfaces', '网络接口'),
                            style: const TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        CmSegmentedSelect<String>(
                          value: family,
                          items: const ['IPv4', 'IPv6'],
                          label: (v) => v,
                          onChanged: (v) => refresh(() => family = v),
                        ),
                        const SizedBox(width: 4),
                        IconButton(
                          tooltip: s.t('Close', '关闭'),
                          icon: const Icon(Icons.close, size: 18),
                          onPressed: () => Navigator.pop(ctx),
                        ),
                      ],
                    ),
                  ),
                  Flexible(
                    child: items.isEmpty
                        ? CmEmptyState(
                            icon: Icons.device_hub,
                            title: s.t('No interfaces', '暂无网络接口'),
                            subtitle: family,
                          )
                        : ListView.separated(
                            shrinkWrap: true,
                            padding: const EdgeInsets.all(14),
                            itemCount: items.length,
                            separatorBuilder: (_, _) =>
                                const SizedBox(height: 8),
                            itemBuilder: (_, i) {
                              final row = items[i];
                              final addr = (row['Address'] ?? '').toString();
                              return CmSurface(
                                padding: const EdgeInsets.all(10),
                                child: Row(
                                  children: [
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Row(
                                            children: [
                                              Flexible(
                                                child: Text(
                                                  (row['Name'] ?? '')
                                                      .toString(),
                                                  style: const TextStyle(
                                                    fontWeight: FontWeight.w600,
                                                  ),
                                                ),
                                              ),
                                              const SizedBox(width: 8),
                                              CmPillBadge(
                                                label: row['Internal'] == true
                                                    ? 'Loopback'
                                                    : 'External',
                                                color: row['Internal'] == true
                                                    ? tokens.caution
                                                    : tokens.accentSignal,
                                              ),
                                            ],
                                          ),
                                          const SizedBox(height: 4),
                                          SelectableText(
                                            '$addr  (${row['Mask'] ?? ''})  MAC: ${row['MAC'] ?? '--'}',
                                            style: CmTheme.tabular(
                                              TextStyle(
                                                fontSize: 12.5,
                                                color: tokens.inkMuted,
                                              ),
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                    IconButton(
                                      tooltip: s.t('Copy', '复制'),
                                      icon: const Icon(
                                        Icons.content_copy,
                                        size: 16,
                                      ),
                                      onPressed: () async {
                                        await Clipboard.setData(
                                          ClipboardData(text: addr),
                                        );
                                        app.notify(
                                          s.t('Copied to clipboard', '已复制到剪贴板'),
                                        );
                                      },
                                    ),
                                  ],
                                ),
                              );
                            },
                          ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    ),
  );
}

Future<void> showTunSettingsDialog(BuildContext context, AppState app) async {
  final s = S(app.zh);
  Json raw;
  try {
    raw = await app.core.generalOptions();
  } catch (e) {
    app.notify(e.toString());
    return;
  }
  if (!context.mounted) return;
  var draft = raw;
  final lists = {
    'nameserver': s.t('DNS Servers', 'DNS 服务器'),
    'fallback': s.t('Fallback DNS Servers', '备用 DNS 服务器'),
    'fake-ip-filter': s.t('Fake IP Filter', 'Fake IP 过滤'),
    'dns-hijack': s.t('DNS Hijacks', 'DNS 劫持'),
  };
  for (final k in lists.keys) {
    draft[k] = List<String>.from(draft[k] as List? ?? const []);
  }
  final inputs = {for (final k in lists.keys) k: TextEditingController()};
  var resets = 0;

  String formatPreview(Json d) {
    final buf = StringBuffer()
      ..writeln('dns:')
      ..writeln('  enable: true')
      ..writeln('  enhanced-mode: fake-ip');
    for (final k in ['nameserver', 'fallback', 'fake-ip-filter']) {
      final items = d[k] as List? ?? const [];
      if (items.isEmpty) {
        buf.writeln('  $k: []');
      } else {
        buf.writeln('  $k:');
        for (final item in items) {
          buf.writeln('    - $item');
        }
      }
    }
    buf
      ..writeln('tun:')
      ..writeln('  enable: true')
      ..writeln("  stack: ${d['stack'] ?? 'gvisor'}");
    final hijack = d['dns-hijack'] as List? ?? const [];
    if (hijack.isEmpty) {
      buf.writeln('  dns-hijack: []');
    } else {
      buf.writeln('  dns-hijack:');
      for (final item in hijack) {
        buf.writeln('    - $item');
      }
    }
    buf
      ..writeln("  auto-route: ${d['auto-route'] == true}")
      ..writeln(
        "  auto-detect-interface: ${d['auto-detect-interface'] == true}",
      );
    if (app.isLinux) {
      buf.writeln("  auto-redirect: ${d['auto-redirect'] == true}");
    }
    return buf.toString();
  }

  Json? saved;
  try {
    saved = await showDialog<Json>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, refresh) {
          final tokens = CmTokens.of(ctx);
          final screen = MediaQuery.sizeOf(ctx);
          final compact = screen.width < 700;

          Widget editorColumn() => SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final entry in lists.entries) ...[
                  Text(
                    entry.value,
                    style: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final (i, item)
                          in (draft[entry.key] as List).indexed)
                        InputChip(
                          label: Text(
                            item.toString(),
                            style: const TextStyle(fontSize: 12),
                          ),
                          onDeleted: () => refresh(() {
                            final list = List<String>.from(
                              draft[entry.key] as List,
                            );
                            list.removeAt(i);
                            draft[entry.key] = list;
                          }),
                        ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: inputs[entry.key],
                          style: const TextStyle(fontSize: 13),
                          decoration: InputDecoration(
                            isDense: true,
                            hintText: s.t('Add entry', '添加条目'),
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(
                                CmTheme.controlRadius,
                              ),
                            ),
                          ),
                          onSubmitted: (v) {
                            final val = v.trim();
                            if (val.isEmpty) return;
                            refresh(() {
                              draft[entry.key] = [
                                ...(draft[entry.key] as List),
                                val,
                              ];
                              inputs[entry.key]!.clear();
                            });
                          },
                        ),
                      ),
                      IconButton(
                        tooltip: s.t('Add entry', '添加条目'),
                        icon: const Icon(Icons.add, size: 18),
                        onPressed: () {
                          final val = inputs[entry.key]!.text.trim();
                          if (val.isEmpty) return;
                          refresh(() {
                            draft[entry.key] = [
                              ...(draft[entry.key] as List),
                              val,
                            ];
                            inputs[entry.key]!.clear();
                          });
                        },
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                ],
                Row(
                  children: [
                    Text(s.t('TUN Stack', 'TUN 协议栈')),
                    const SizedBox(width: 10),
                    Expanded(
                      child: CmSegmentedSelect<String>(
                        value: (draft['stack'] ?? 'gvisor').toString(),
                        items: const ['gvisor', 'system', 'mixed'],
                        label: (v) => v,
                        onChanged: (v) => refresh(() => draft['stack'] = v),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: Text(s.t('Auto Detect Interface', '自动检测接口')),
                    ),
                    CmSwitch(
                      label: s.t('Auto Detect Interface', '自动检测接口'),
                      value: draft['auto-detect-interface'] == true,
                      onChanged: () => refresh(
                        () => draft['auto-detect-interface'] =
                            draft['auto-detect-interface'] != true,
                      ),
                      compact: true,
                    ),
                  ],
                ),
                if (draft['auto-detect-interface'] != true)
                  TextFormField(
                    key: ValueKey('tun-iface-$resets'),
                    initialValue: (draft['interface-name'] ?? '').toString(),
                    decoration: InputDecoration(
                      isDense: true,
                      labelText: s.t('Interface Name', '接口名称'),
                    ),
                    onChanged: (v) =>
                        refresh(() => draft['interface-name'] = v.trim()),
                  ),
                if (app.isLinux) ...[
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(child: Text(s.t('Auto Redirect', '自动重定向'))),
                      CmSwitch(
                        label: s.t('Auto Redirect', '自动重定向'),
                        value: draft['auto-redirect'] == true,
                        onChanged: () => refresh(
                          () => draft['auto-redirect'] =
                              draft['auto-redirect'] != true,
                        ),
                        compact: true,
                      ),
                    ],
                  ),
                  if (draft['auto-redirect'] == true) ...[
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            s.t('Auto Route (Auto Redirect)', '自动路由（自动重定向）'),
                          ),
                        ),
                        CmSwitch(
                          label: s.t(
                            'Auto Route (Auto Redirect)',
                            '自动路由（自动重定向）',
                          ),
                          value: draft['auto-route'] == true,
                          onChanged: () => refresh(
                            () => draft['auto-route'] =
                                draft['auto-route'] != true,
                          ),
                          compact: true,
                        ),
                      ],
                    ),
                  ],
                ],
              ],
            ),
          );

          Widget previewBox() => CmSurface(
            padding: const EdgeInsets.all(10),
            color: tokens.bgCanvas,
            child: SingleChildScrollView(
              child: SelectableText(
                formatPreview(draft),
                style: const TextStyle(
                  fontFamily: 'monospace',
                  fontSize: 12,
                  height: 1.45,
                ),
              ),
            ),
          );

          return AlertDialog(
            insetPadding: EdgeInsets.symmetric(
              horizontal: compact ? 16 : 32,
              vertical: 20,
            ),
            title: Text(s.t('TUN Mode Settings', 'TUN 模式设置')),
            content: SizedBox(
              width: compact
                  ? screen.width - 48
                  : (screen.width - 140).clamp(600.0, 900.0),
              height: compact
                  ? (screen.height * 0.65).clamp(240.0, 520.0)
                  : (screen.height - 200).clamp(260.0, 480.0),
              child: compact
                  ? editorColumn()
                  : Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Expanded(flex: 5, child: editorColumn()),
                        const SizedBox(width: 12),
                        Expanded(flex: 4, child: previewBox()),
                      ],
                    ),
            ),
            actions: [
              TextButton(
                onPressed: () async {
                  try {
                    final defaults = await app.core.generalOptions(
                      key: 'defaults',
                    );
                    if (ctx.mounted) {
                      refresh(() {
                        draft = Map<String, dynamic>.from(defaults);
                        resets++;
                        for (final k in lists.keys) {
                          draft[k] = List<String>.from(
                            draft[k] as List? ?? const [],
                          );
                        }
                      });
                    }
                  } catch (e) {
                    app.notify(e.toString());
                  }
                },
                child: Text(s.t('Reset', '重置')),
              ),
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: Text(s.t('Cancel', '取消')),
              ),
              CmActionButton(
                label: s.t('Save', '保存'),
                primary: true,
                onPressed: () => Navigator.pop(ctx, draft),
              ),
            ],
          );
        },
      ),
    );
  } finally {
    for (final ctl in inputs.values) {
      ctl.dispose();
    }
  }
  if (saved != null) {
    await app.setSetting('tunOptions', saved);
  }
}
