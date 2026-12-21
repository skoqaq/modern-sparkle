part of 'main.dart';

const defaultTestScript = '''def main(ctx, metadata):
  ip = ctx.resolve_ip(metadata["host"])
  if ip == "":
    return "DIRECT"
  region = ctx.geoip(ip)
  if region == "CN":
    return "DIRECT"
  return "Proxy"''';

extension _CoreToolViews on _ClientState {
  Widget _fieldset(BuildContext ctx, String title, Widget child) {
    final theme = Theme.of(ctx);
    return Stack(
      clipBehavior: Clip.none,
      children: [
        Container(
          width: double.infinity,
          margin: const EdgeInsets.only(top: 10),
          padding: const EdgeInsets.fromLTRB(10, 12, 10, 8),
          decoration: BoxDecoration(
            border: Border.all(color: theme.dividerColor),
            borderRadius: BorderRadius.circular(3),
          ),
          child: child,
        ),
        Positioned(
          top: 1,
          left: 8,
          child: ColoredBox(
            color: theme.scaffoldBackgroundColor,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6),
              child: Text(
                title,
                style: TextStyle(
                  fontSize: 13,
                  color: theme.colorScheme.onSurface.withValues(alpha: .8),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Future<void> previewConfig() async => operate(() async {
    final text = await api.call('preview-config') as String;
    final lines = text.split('\n');
    final keys = <(String, GlobalKey)>[];
    final rx = RegExp(r'^([A-Za-z0-9_-]+):');
    for (final line in lines) {
      final m = rx.firstMatch(line);
      if (m != null) keys.add((m.group(1)!, GlobalKey()));
    }
    final keyByLine = <int, GlobalKey>{};
    var cursor = 0;
    for (var i = 0; i < lines.length && cursor < keys.length; i++) {
      final m = rx.firstMatch(lines[i]);
      if (m != null && m.group(1) == keys[cursor].$1) {
        keyByLine[i] = keys[cursor].$2;
        cursor++;
      }
    }
    if (!mounted) return;
    await showDialog<void>(
      context: nav.currentContext!,
      builder: (ctx) {
        final screen = MediaQuery.sizeOf(ctx);
        final dark = Theme.of(ctx).brightness == Brightness.dark;
        return CallbackShortcuts(
          bindings: {
            const SingleActivator(LogicalKeyboardKey.escape): () =>
                Navigator.pop(ctx),
          },
          child: Dialog(
            insetPadding: const EdgeInsets.symmetric(
              horizontal: 24,
              vertical: 24,
            ),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(5),
            ),
            backgroundColor: dark ? const Color(0xff1e1e1e) : Colors.white,
            child: SizedBox(
              width: (screen.width - 200).clamp(460.0, 1100.0),
              height: (screen.height - 100).clamp(310.0, 900.0),
              child: Stack(
                children: [
                  Positioned.fill(
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.fromLTRB(18, 16, 44, 54),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          for (final (i, line) in lines.indexed)
                            SelectableText(
                              line,
                              key: keyByLine[i],
                              style: TextStyle(
                                fontFamily: 'monospace',
                                fontSize:
                                    (settings['editorFontSize'] as num? ?? 13)
                                        .toDouble(),
                                height: 1.4,
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                  if (keys.isNotEmpty)
                    CfwSectionNavigator(
                      labels: keys.map((k) => k.$1).toList(),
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
                  Positioned(
                    right: 28,
                    bottom: 12,
                    child: Tooltip(
                      message: 'Esc',
                      child: Material(
                        color: const Color(0xffea4079),
                        borderRadius: BorderRadius.circular(3),
                        child: InkWell(
                          borderRadius: BorderRadius.circular(3),
                          onTap: () => Navigator.pop(ctx),
                          child: const SizedBox(
                            width: 30,
                            height: 30,
                            child: Icon(
                              Icons.close,
                              size: 20,
                              color: Colors.white,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  });

  Future<void> dnsDialog() async {
    var host = '', type = 'A', error = '', working = false;
    Json result = {};
    await showDialog<void>(
      context: nav.currentContext!,
      builder: (_) => StatefulBuilder(
        builder: (ctx, refresh) {
          Future<void> lookup() async {
            if (working) return;
            if (host.trim().isEmpty) {
              refresh(() {
                error = tr('Please input domain', '请输入要解析的域名');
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
              final response =
                  await api.call('dns-query', {
                        'name': host.trim(),
                        'key': type.trim().isEmpty ? 'A' : type.trim(),
                      })
                      as Json;
              if (ctx.mounted) refresh(() => result = response);
            } catch (e) {
              if (ctx.mounted) refresh(() => error = e.toString());
            } finally {
              if (ctx.mounted) refresh(() => working = false);
            }
          }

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
            43: 'DS',
            46: 'RRSIG',
            48: 'DNSKEY',
            64: 'SVCB',
            65: 'HTTPS',
            257: 'CAA',
          };
          const statuses = {
            0: 'NOERROR',
            1: 'FORMERR',
            2: 'SERVFAIL',
            3: 'NXDOMAIN',
            4: 'NOTIMP',
            5: 'REFUSED',
            6: 'YXDOMAIN',
            7: 'YXRRSET',
            8: 'NXRRSET',
            9: 'NOTAUTH',
            10: 'NOTZONE',
            16: 'BADVERS',
          };
          final theme = Theme.of(ctx);
          return CallbackShortcuts(
            bindings: {
              const SingleActivator(LogicalKeyboardKey.escape): () =>
                  Navigator.pop(ctx),
            },
            child: Dialog(
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(2),
              ),
              backgroundColor: theme.scaffoldBackgroundColor,
              child: ConstrainedBox(
                constraints: const BoxConstraints(
                  minWidth: 450,
                  maxWidth: 650,
                  maxHeight: 520,
                ),
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 6),
                        child: Text(
                          tr('DNS Query', 'DNS 查询'),
                          style: const TextStyle(fontSize: 18),
                        ),
                      ),
                      const SizedBox(height: 8),
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 6),
                        child: Row(
                          children: [
                            Expanded(
                              child: TextFormField(
                                autofocus: true,
                                decoration: InputDecoration(
                                  isDense: true,
                                  hintText: tr('Host', '主机'),
                                  contentPadding: const EdgeInsets.symmetric(
                                    horizontal: 8,
                                    vertical: 8,
                                  ),
                                  border: OutlineInputBorder(
                                    borderRadius: BorderRadius.circular(3),
                                  ),
                                ),
                                onChanged: (v) => host = v,
                                onFieldSubmitted: (_) => lookup(),
                              ),
                            ),
                            const SizedBox(width: 8),
                            SizedBox(
                              width: 80,
                              child: TextFormField(
                                initialValue: type,
                                decoration: InputDecoration(
                                  isDense: true,
                                  hintText: tr('Type', '类型'),
                                  contentPadding: const EdgeInsets.symmetric(
                                    horizontal: 8,
                                    vertical: 8,
                                  ),
                                  border: OutlineInputBorder(
                                    borderRadius: BorderRadius.circular(3),
                                  ),
                                ),
                                onChanged: (v) => type = v,
                                onFieldSubmitted: (_) => lookup(),
                              ),
                            ),
                            const SizedBox(width: 8),
                            ElevatedButton(
                              style: ElevatedButton.styleFrom(
                                backgroundColor: const Color(0xff14a53a),
                                foregroundColor: Colors.white,
                                elevation: 0,
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 16,
                                  vertical: 8,
                                ),
                                shape: const StadiumBorder(),
                              ),
                              onPressed: working ? null : lookup,
                              child: Text(
                                working
                                    ? tr('Working…', '查询中…')
                                    : tr('Lookup', '查询'),
                                style: const TextStyle(fontSize: 14),
                              ),
                            ),
                          ],
                        ),
                      ),
                      if (error.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(12, 10, 12, 0),
                          child: SelectableText(
                            error,
                            style: const TextStyle(
                              fontSize: 13,
                              color: Colors.red,
                            ),
                          ),
                        ),
                      if (result.isNotEmpty)
                        Flexible(
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(maxHeight: 360),
                            child: SingleChildScrollView(
                              padding: const EdgeInsets.fromLTRB(6, 8, 6, 4),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  Row(
                                    children: [
                                      Expanded(
                                        child: _fieldset(
                                          ctx,
                                          tr('Server', '服务器'),
                                          SelectableText(
                                            result['Server']?.toString() ?? '',
                                            style: const TextStyle(
                                              fontSize: 13,
                                            ),
                                          ),
                                        ),
                                      ),
                                      const SizedBox(width: 8),
                                      Expanded(
                                        child: _fieldset(
                                          ctx,
                                          tr('Status', '状态'),
                                          SelectableText(
                                            statuses[result['Status']] ??
                                                result['Status'].toString(),
                                            style: const TextStyle(
                                              fontSize: 13,
                                            ),
                                          ),
                                        ),
                                      ),
                                      const SizedBox(width: 8),
                                      Expanded(
                                        child: _fieldset(
                                          ctx,
                                          tr('Flags', '标志'),
                                          SelectableText(
                                            [
                                              for (final flag in [
                                                'TC',
                                                'RD',
                                                'RA',
                                                'AD',
                                                'CD',
                                              ])
                                                if (result[flag] == true) flag,
                                            ].join(' '),
                                            style: const TextStyle(
                                              fontSize: 13,
                                            ),
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                  for (final record in [
                                    ('Answer', '应答'),
                                    ('Authority', '权威记录'),
                                    ('Additional', '附加记录'),
                                    ('Question', '请求记录'),
                                  ])
                                    if ((result[record.$1] as List?)
                                            ?.isNotEmpty ==
                                        true) ...[
                                      const SizedBox(height: 8),
                                      _fieldset(
                                        ctx,
                                        tr(record.$1, record.$2),
                                        Table(
                                          columnWidths: const {
                                            0: FlexColumnWidth(2),
                                            1: IntrinsicColumnWidth(),
                                            2: IntrinsicColumnWidth(),
                                            3: FlexColumnWidth(2.4),
                                          },
                                          defaultVerticalAlignment:
                                              TableCellVerticalAlignment.middle,
                                          children: [
                                            for (final row in result[record.$1])
                                              TableRow(
                                                children: [
                                                  Padding(
                                                    padding:
                                                        const EdgeInsets.only(
                                                          right: 12,
                                                          bottom: 3,
                                                        ),
                                                    child: SelectableText(
                                                      (row['name'] ??
                                                              row['Name'] ??
                                                              '')
                                                          .toString(),
                                                      style: const TextStyle(
                                                        fontSize: 13,
                                                      ),
                                                    ),
                                                  ),
                                                  Padding(
                                                    padding:
                                                        const EdgeInsets.only(
                                                          right: 12,
                                                          bottom: 3,
                                                        ),
                                                    child: SelectableText(
                                                      (row['TTL'] ?? '')
                                                          .toString(),
                                                      style: const TextStyle(
                                                        fontSize: 13,
                                                      ),
                                                    ),
                                                  ),
                                                  Padding(
                                                    padding:
                                                        const EdgeInsets.only(
                                                          right: 12,
                                                          bottom: 3,
                                                        ),
                                                    child: SelectableText(
                                                      (types[row['type'] ??
                                                                  row['Qtype']] ??
                                                              row['type'] ??
                                                              row['Qtype'] ??
                                                              '')
                                                          .toString(),
                                                      style: const TextStyle(
                                                        fontSize: 13,
                                                      ),
                                                    ),
                                                  ),
                                                  Padding(
                                                    padding:
                                                        const EdgeInsets.only(
                                                          bottom: 3,
                                                        ),
                                                    child: SelectableText(
                                                      (row['data'] ?? '')
                                                          .toString(),
                                                      style: const TextStyle(
                                                        fontSize: 13,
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
                        ),
                    ],
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Future<void> scriptDialog() async {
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
            (settings['testScriptContent'] as String?) ?? defaultTestScript,
        working = false,
        result = '',
        failed = false;
    await showDialog<void>(
      context: nav.currentContext!,
      builder: (_) => StatefulBuilder(
        builder: (ctx, refresh) {
          Future<void> run() async {
            if (working) return;
            refresh(() {
              working = true;
              result = '';
            });
            try {
              final output =
                  await api.call('script-test', {'text': script, 'value': data})
                      as Json;
              if (ctx.mounted) {
                refresh(() {
                  failed = false;
                  result =
                      tr('Success, result: ', '执行成功，结果：') +
                      output['result'].toString();
                });
              }
            } catch (e) {
              if (ctx.mounted) {
                refresh(() {
                  failed = true;
                  result = tr('Fail, error: ', '执行失败，错误：') + e.toString();
                });
              }
            } finally {
              if (ctx.mounted) refresh(() => working = false);
            }
          }

          final screen = MediaQuery.sizeOf(ctx);
          Widget choice(
            String label,
            String key,
            List<String> labels,
            List<dynamic> options,
          ) => Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(label),
              const SizedBox(width: 8),
              Flexible(
                child: CfwSelect<dynamic>(
                  value: data[key],
                  items: options,
                  label: (v) => labels[options.indexOf(v)],
                  onChanged: (v) => refresh(() => data[key] = v),
                ),
              ),
            ],
          );
          Widget squareBtn(
            Color color,
            IconData icon,
            String tooltip,
            VoidCallback? onTap,
          ) => Tooltip(
            message: tooltip,
            child: Material(
              color: color,
              borderRadius: BorderRadius.circular(3),
              child: InkWell(
                borderRadius: BorderRadius.circular(3),
                onTap: onTap,
                child: SizedBox(
                  width: 30,
                  height: 30,
                  child: Icon(icon, size: 20, color: Colors.white),
                ),
              ),
            ),
          );
          return Theme(
            data: ThemeData.dark(useMaterial3: false),
            child: CallbackShortcuts(
              bindings: {
                const SingleActivator(LogicalKeyboardKey.escape): () =>
                    Navigator.pop(ctx),
                const SingleActivator(LogicalKeyboardKey.keyS, control: true):
                    run,
              },
              child: Dialog(
                insetPadding: const EdgeInsets.symmetric(
                  horizontal: 24,
                  vertical: 24,
                ),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(5),
                ),
                backgroundColor: const Color(0xff1c1c1c),
                child: SizedBox(
                  width: (screen.width - 200).clamp(460, 1100),
                  height: (screen.height - 100).clamp(310, 900),
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(24, 12, 24, 12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          tr('Script Test', '脚本测试'),
                          style: const TextStyle(fontSize: 18),
                        ),
                        const SizedBox(height: 8),
                        choice(
                          tr('Type', '类型'),
                          'type',
                          [
                            'HTTP',
                            'HTTP Connect',
                            'Socks4',
                            'Socks5',
                            'Redir',
                            'TProxy',
                            'TUN',
                            'Tunnel',
                          ],
                          [2, 3, 4, 5, 6, 7, 8, 9],
                        ),
                        const SizedBox(height: 4),
                        Wrap(
                          spacing: 28,
                          children: [
                            choice(
                              tr('Network', '网络'),
                              'network',
                              ['TCP', 'UDP'],
                              [0, 1],
                            ),
                            choice(
                              tr('DNS Mode', 'DNS 模式'),
                              'dnsMode',
                              ['normal', 'fake-ip', 'redir-host'],
                              ['normal', 'fake-ip', 'redir-host'],
                            ),
                          ],
                        ),
                        const SizedBox(height: 4),
                        LayoutBuilder(
                          builder: (_, box) => Wrap(
                            spacing: 12,
                            runSpacing: 4,
                            children: [
                              for (final f in [
                                ('Host', '主机', 'host'),
                                ('Source IP', '源 IP', 'sourceIP'),
                                ('Source Port', '源端口', 'sourcePort'),
                                ('Destination IP', '目标 IP', 'destinationIP'),
                                ('Destination Port', '目标端口', 'destinationPort'),
                                ('Process Path', '进程路径', 'processPath'),
                              ])
                                SizedBox(
                                  width: (box.maxWidth - 12) / 2,
                                  height: 26,
                                  child: Row(
                                    children: [
                                      Text(
                                        tr(f.$1, f.$2),
                                        style: const TextStyle(fontSize: 12),
                                      ),
                                      const SizedBox(width: 6),
                                      Expanded(
                                        child: TextFormField(
                                          initialValue: data[f.$3],
                                          style: const TextStyle(fontSize: 13),
                                          onChanged: (v) => data[f.$3] = v,
                                          decoration: const InputDecoration(
                                            isDense: true,
                                            filled: true,
                                            contentPadding:
                                                EdgeInsets.symmetric(
                                                  horizontal: 6,
                                                  vertical: 3,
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
                        const SizedBox(height: 8),
                        Expanded(
                          child: Stack(
                            children: [
                              Positioned.fill(
                                child: TextFormField(
                                  initialValue: script,
                                  autofocus: true,
                                  expands: true,
                                  minLines: null,
                                  maxLines: null,
                                  textAlignVertical: TextAlignVertical.top,
                                  style: TextStyle(
                                    fontFamily: 'monospace',
                                    fontSize:
                                        (settings['editorFontSize'] as num? ??
                                                14)
                                            .toDouble(),
                                  ),
                                  decoration: const InputDecoration(
                                    filled: true,
                                    border: InputBorder.none,
                                  ),
                                  onChanged: (v) => script = v,
                                ),
                              ),
                              Positioned(
                                right: 12,
                                bottom: 10,
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    squareBtn(
                                      const Color(0xffea4079),
                                      Icons.close,
                                      'Esc',
                                      () => Navigator.pop(ctx),
                                    ),
                                    const SizedBox(width: 10),
                                    squareBtn(
                                      const Color(0xff06b6d4),
                                      Icons.article,
                                      tr('Document', '文档'),
                                      () => operate(
                                        () => api.call('script-docs'),
                                      ),
                                    ),
                                    const SizedBox(width: 10),
                                    squareBtn(
                                      working
                                          ? Colors.grey
                                          : const Color(0xff41b883),
                                      working
                                          ? Icons.pending
                                          : Icons.play_arrow,
                                      working
                                          ? tr('Please wait', '请稍候')
                                          : tr('Test (Ctrl+S)', '测试（Ctrl+S）'),
                                      working ? null : run,
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                        if (result.isNotEmpty) ...[
                          const SizedBox(height: 6),
                          SelectableText(
                            result,
                            maxLines: 3,
                            style: TextStyle(
                              fontSize: 13,
                              color: failed
                                  ? const Color(0xffff8585)
                                  : const Color(0xff41b883),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
    await sync();
  }
}
