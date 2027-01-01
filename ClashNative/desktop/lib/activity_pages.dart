part of 'main.dart';

extension _ActivityPages on _ClientState {
  Widget stockButton(
    String label,
    Color color,
    VoidCallback tap, {
    double? width,
    double height = 26,
    double size = 14,
  }) => Material(
    color: color,
    borderRadius: BorderRadius.circular(3),
    child: InkWell(
      onTap: tap,
      child: Container(
        width: width,
        height: height,
        alignment: Alignment.center,
        padding: const EdgeInsets.symmetric(horizontal: 6),
        child: Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: size,
            color: Colors.white,
            letterSpacing: 0,
          ),
        ),
      ),
    ),
  );
  Widget searchBox(
    TextEditingController controller,
    String hint,
    double height,
    ValueChanged<String> change,
  ) => SizedBox(
    height: height,
    child: TextField(
      controller: controller,
      style: TextStyle(fontSize: height < 30 ? 14 : 16),
      onChanged: change,
      textAlignVertical: TextAlignVertical.center,
      decoration: InputDecoration(
        isDense: true,
        hintText: hint,
        contentPadding: const EdgeInsets.symmetric(horizontal: 10),
        border: const OutlineInputBorder(),
        enabledBorder: OutlineInputBorder(
          borderSide: BorderSide(
            color: Theme.of(nav.currentContext!).dividerColor,
          ),
        ),
        suffixIconConstraints: const BoxConstraints(maxWidth: 25),
        suffixIcon: ValueListenableBuilder(
          valueListenable: controller,
          builder: (_, v, _) => v.text.isEmpty
              ? const SizedBox.shrink()
              : Tooltip(
                  message: tr('Clear', '清空'),
                  child: Semantics(
                    button: true,
                    label: tr('Clear', '清空'),
                    child: InkWell(
                      onTap: () {
                        controller.clear();
                        change('');
                      },
                      child: const Icon(Icons.close, size: 16),
                    ),
                  ),
                ),
        ),
      ),
    ),
  );
  static final logFields = RegExp(
    r'\b(time|level|msg)=("(?:\\.|[^"\\])*"|[^\s]+)',
  );
  Map<String, String> parseLog(String line) {
    final obj = <String, String>{};
    for (final m in logFields.allMatches(line)) {
      var v = m[2]!;
      if (v.startsWith('"')) {
        try {
          v = jsonDecode(v) as String;
        } on FormatException {
          v = v.substring(1, v.length - 1);
        }
      }
      obj[m[1]!] = v;
    }
    return obj;
  }

  Widget logRow(Json obj, String line) {
    final msg = (obj['msg'] ?? line).toString(),
        level = (obj['level'] ?? 'info').toString();
    final addr = RegExp(r'\s-->\s(\S+)').firstMatch(msg)?.group(1) ?? '';
    final time = (obj['time'] ?? '')
        .toString()
        .split('T')
        .last
        .split('.')
        .first;
    final dark = Theme.of(nav.currentContext!).brightness == Brightness.dark;
    final color = switch (level) {
      'debug' => dark ? const Color(0xffeeee39) : const Color(0xff9b9b02),
      'warning' || 'warn' || 'error' => const Color(0xffd44545),
      _ => const Color(0xff13af42),
    };
    final emoji = switch (level) {
      'debug' => '🪲 ',
      'warning' || 'warn' => '‼️ ',
      'error' => '❌ ',
      _ => '✅ ',
    };
    final proto = RegExp(r'^\[(TCP|UDP)\]').firstMatch(msg)?.group(1);
    final addrHost = _logHost(addr);
    return GestureDetector(
      onSecondaryTapUp: addrHost.isEmpty
          ? null
          : (d) => _showRuleMenuAt(d.globalPosition, host: addrHost),
      child: InkWell(
        onTap: addr.isEmpty
            ? null
            : () async {
                await Clipboard.setData(ClipboardData(text: addr));
                notify(tr('Copied to clipboard', '已复制到剪贴板'));
              },
        child: Container(
          padding: const EdgeInsets.fromLTRB(20, 5, 10, 5),
          decoration: BoxDecoration(
            border: Border(
              bottom: BorderSide(
                color: Theme.of(nav.currentContext!).dividerColor,
              ),
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      emoji + (proto ?? level),
                      style: TextStyle(color: color, fontSize: 14),
                    ),
                  ),
                  Text(
                    time,
                    style: const TextStyle(fontSize: 12, color: Colors.grey),
                  ),
                ],
              ),
              if (addr.isNotEmpty)
                Text(addr, style: const TextStyle(fontSize: 16)),
              SelectableText(
                msg,
                style: const TextStyle(fontSize: 14, height: 1.4),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget logPage() {
    RegExp? pattern;
    try {
      pattern = RegExp(logNeedle, caseSensitive: false);
    } on FormatException {
      pattern = null;
    }
    final filtered = <(Json, String)>[];
    for (final v in logs) {
      final line = v.toString();
      if (pattern != null && !pattern.hasMatch(line)) continue;
      final obj = parseLog(line);
      if (requestLogLevel == 'info' && obj['level'] == 'debug') continue;
      filtered.add((obj, line));
    }
    final rows = filtered.length > 200
        ? filtered.sublist(filtered.length - 200)
        : filtered;
    if (logStickToBottom && rows.isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (logScroll.hasClients && logStickToBottom) {
          logScroll.jumpTo(logScroll.position.maxScrollExtent);
        }
      });
    }
    final active = state['connected'] == true && !logsStopped;
    return Column(
      children: [
        pageHeader(
          child: LayoutBuilder(
            builder: (_, b) {
              final small = b.maxWidth < 570;
              return Row(
                children: [
                  Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        tr('Request Logs', '请求日志'),
                        style: TextStyle(fontSize: small ? 17 : 20),
                      ),
                      Text(
                        tr('mode: ', '模式：') +
                            optionLabel(settings['mode'] ?? 'rule'),
                        style: const TextStyle(fontSize: 15),
                      ),
                    ],
                  ),
                  SizedBox(width: small ? 7 : 16),
                  Expanded(
                    child: searchBox(
                      logFilter,
                      tr('Search', '搜索'),
                      35,
                      (v) => repaint(() => logNeedle = v),
                    ),
                  ),
                  SizedBox(width: small ? 7 : 16),
                  SizedBox(
                    width: small ? 96 : 120,
                    child: CfwSelect<String>(
                      value: requestLogLevel,
                      items: const ['info', 'debug'],
                      label: (level) =>
                          tr(level, level == 'info' ? '常规' : '调试'),
                      onChanged: (level) =>
                          repaint(() => requestLogLevel = level),
                    ),
                  ),
                  SizedBox(width: small ? 5 : 16),
                  stockButton(
                    tr('Clear', '清空'),
                    const Color(0xff299e11),
                    () => repaint(() => logs = []),
                    width: small ? 43 : 70,
                    height: 30,
                  ),
                  const SizedBox(width: 6),
                  stockButton(
                    active ? tr('Stop', '停止') : tr('Start', '开始'),
                    active ? const Color(0xfff55d5d) : const Color(0xff139eb9),
                    () {
                      repaint(() => logsStopped = active);
                      poll();
                    },
                    width: small ? 43 : 70,
                    height: 30,
                  ),
                ],
              );
            },
          ),
        ),
        Expanded(
          child: rows.isEmpty
              ? Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        tr('Empty log list', '暂无日志'),
                        style: const TextStyle(
                          fontSize: 18,
                          color: Colors.grey,
                        ),
                      ),
                      Text(
                        tr(
                          'Refresh your browser to make requests.',
                          '刷新浏览器即可产生请求。',
                        ),
                        style: const TextStyle(
                          fontSize: 14,
                          color: Colors.grey,
                        ),
                      ),
                    ],
                  ),
                )
              : NotificationListener<ScrollNotification>(
                  onNotification: (n) {
                    if (n.metrics.maxScrollExtent > 0) {
                      logStickToBottom =
                          n.metrics.pixels >= n.metrics.maxScrollExtent - 24;
                    }
                    return false;
                  },
                  child: ListView.builder(
                    controller: logScroll,
                    itemCount: rows.length,
                    itemBuilder: (_, i) => logRow(rows[i].$1, rows[i].$2),
                  ),
                ),
        ),
      ],
    );
  }

  void queryConnections(String v) {
    filterTimer?.cancel();
    filterTimer = Timer(const Duration(milliseconds: 100), () {
      if (!mounted) return;
      needle = v;
      connOffset = 0;
      if (connectionScroll.hasClients) connectionScroll.jumpTo(0);
      poll();
    });
  }

  String? _activeProfileId() {
    final idx = (catalog['index'] as num?)?.toInt() ?? -1;
    if (idx < 0 || idx >= files.length) return null;
    return (files[idx]['time'] ?? '').toString();
  }

  String _domainSuffix(String host) {
    final clean = host.trim().toLowerCase();
    final parts = clean.split('.');
    if (parts.length <= 2) return clean;
    return '${parts[parts.length - 2]}.${parts.last}';
  }

  Future<void> _addQuickRule(String rule) async {
    final id = _activeProfileId();
    if (id == null || id.isEmpty) {
      notify(tr('Select a profile first', '请先选择一个配置文件'));
      return;
    }
    await operate(() async {
      final res = Map<String, dynamic>.from(
        await api.call('profile-add-rule', {'id': id, 'text': rule}) as Map,
      );
      if (res['added'] == true) {
        notify('${tr('Rule added', '已添加规则')}: $rule');
      } else {
        notify('${tr('Rule already exists', '规则已存在')}: $rule');
      }
    });
  }

  Future<void> _showRuleMenuAt(
    Offset globalPos, {
    String? host,
    String? process,
    String? connId,
    List<String> chain = const [],
  }) async {
    final ctx = nav.currentContext;
    if (ctx == null) return;
    final cleanHost = (host ?? '').trim();
    final parsedAddr = InternetAddress.tryParse(cleanHost);
    final isIp = parsedAddr != null;
    final isIpv6 = parsedAddr?.type == InternetAddressType.IPv6;
    final isDomain = cleanHost.isNotEmpty && !isIp;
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

    final entries = <PopupMenuEntry<String>>[];
    if (cleanHost.isNotEmpty) {
      final ruleType = isDomain
          ? 'DOMAIN'
          : isIpv6
          ? 'IP-CIDR6'
          : 'IP-CIDR';
      final payload = isDomain
          ? cleanHost
          : isIpv6
          ? '$cleanHost/128'
          : '$cleanHost/32';
      for (final policy in targets) {
        final rule = isDomain
            ? '$ruleType,$payload,$policy'
            : '$ruleType,$payload,$policy,no-resolve';
        entries.add(
          PopupMenuItem<String>(
            value: 'rule:$rule',
            child: Text('$ruleType · $policy ($payload)'),
          ),
        );
      }
      if (isDomain && suffix.isNotEmpty && suffix != cleanHost) {
        for (final policy in targets) {
          final rule = 'DOMAIN-SUFFIX,$suffix,$policy';
          entries.add(
            PopupMenuItem<String>(
              value: 'rule:$rule',
              child: Text('DOMAIN-SUFFIX · $policy ($suffix)'),
            ),
          );
        }
      }
    }
    if (cleanProc.isNotEmpty) {
      for (final policy in targets.take(2)) {
        final rule = 'PROCESS-NAME,$cleanProc,$policy';
        entries.add(
          PopupMenuItem<String>(
            value: 'rule:$rule',
            child: Text('PROCESS-NAME · $policy ($cleanProc)'),
          ),
        );
      }
    }
    if (cleanHost.isNotEmpty) {
      if (entries.isNotEmpty) entries.add(const PopupMenuDivider());
      entries.add(
        PopupMenuItem<String>(
          value: 'copy:$cleanHost',
          child: Text(tr('Copy Host', '复制地址')),
        ),
      );
    }
    if (connId != null && connId.isNotEmpty) {
      entries.add(
        PopupMenuItem<String>(
          value: 'close:$connId',
          child: Text(tr('Close Connection', '关闭连接')),
        ),
      );
    }
    if (entries.isEmpty) return;

    final box = Overlay.of(ctx).context.findRenderObject() as RenderBox?;
    if (box == null) return;
    final picked = await showMenu<String>(
      context: ctx,
      position: RelativeRect.fromRect(
        Rect.fromLTWH(globalPos.dx, globalPos.dy, 1, 1),
        Offset.zero & box.size,
      ),
      items: entries,
    );
    if (picked == null) return;
    if (picked.startsWith('rule:')) {
      await _addQuickRule(picked.substring(5));
    } else if (picked.startsWith('copy:')) {
      await Clipboard.setData(ClipboardData(text: picked.substring(5)));
      notify(tr('Copied to clipboard', '已复制到剪贴板'));
    } else if (picked.startsWith('close:')) {
      await operate(() => api.call('close', {'id': picked.substring(6)}));
    }
  }

  String _logHost(String addr) {
    final s = addr.trim();
    if (s.startsWith('[')) {
      final end = s.indexOf(']');
      if (end > 1) return s.substring(1, end);
      return s;
    }
    final first = s.indexOf(':');
    if (first > 0 && s.indexOf(':', first + 1) < 0) {
      return s.substring(0, first);
    }
    return s;
  }

  String connectionHost(Json m) {
    final host = m['host']?.toString() ?? '';
    final address = host.isEmpty ? m['destinationIP']?.toString() ?? '' : host;
    final isIpv6 =
        InternetAddress.tryParse(address)?.type == InternetAddressType.IPv6;
    final display = isIpv6 ? '[$address]' : address;
    return '$display:${m['destinationPort'] ?? ''}';
  }

  Future<void> connectionDetail(Json c) async {
    final m = Map<String, dynamic>.from(c['metadata'] ?? {}),
        chain = List<String>.from(c['chains'] ?? []);
    final started = DateTime.tryParse((c['start'] ?? '').toString())?.toLocal();
    String two(int v) => v.toString().padLeft(2, '0');
    final startLabel = started == null
        ? (c['start'] ?? '').toString()
        : '${two(started.month)}-${two(started.day)} ${two(started.hour)}:${two(started.minute)}:${two(started.second)}';
    final upSpd = (c['uploadSpeed'] ?? 0) as num;
    final dnSpd = (c['downloadSpeed'] ?? 0) as num;
    // Pausing the list freezes the snapshot; it does not close connections.
    final alive = (c['closed'] ?? false) != true;
    String dash(dynamic v) {
      final s = (v ?? '').toString().trim();
      return s.isEmpty ? '--' : s;
    }

    final fields = <String, String>{
      tr('Host', '主机'): dash(m['host']),
      tr('Network', '网络'): dash((m['network'] ?? '').toString().toUpperCase()),
      tr('Speed', '速度'): '↑${traffic(upSpd)}/s ↓${traffic(dnSpd)}/s',
      tr('Traffic', '流量'):
          '↑${traffic(c['upload'] ?? 0)} ↓${traffic(c['download'] ?? 0)}',
      tr(
        'Source',
        '源地址',
      ): '${m['sourceIP'] ?? ''}:${m['sourcePort'] ?? ''} (${m['type'] ?? ''})',
      tr('Destination', '目标地址'): dash(connectionHost(m)),
      tr('Rule', '规则'): '${dash(c['rule'])} (${dash(c['rulePayload'])})',
      tr('Process Path', '进程路径'): dash(m['processPath']),
      tr('Chains', '代理链'): dash(chain.reversed.join(' - ')),
      tr('DNS Mode', 'DNS 模式'): dash(m['dnsMode']),
      tr('Start Time', '开始时间'): dash(startLabel),
    };
    await showDialog<void>(
      context: nav.currentContext!,
      builder: (ctx) => Dialog(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 480, maxHeight: 545),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                title: Row(
                  children: [
                    Text(tr('Connection Info', '连接详情')),
                    const SizedBox(width: 8),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: alive
                            ? const Color(0xff14bb52)
                            : const Color(0xfff55d5d),
                        borderRadius: BorderRadius.circular(3),
                      ),
                      child: Text(
                        alive ? tr('Alive', '活跃') : tr('Closed', '已关闭'),
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 11,
                        ),
                      ),
                    ),
                  ],
                ),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Builder(
                      builder: (btnCtx) => IconButton(
                        tooltip: tr('Add Rule', '添加规则'),
                        icon: const Icon(Icons.playlist_add),
                        onPressed: () {
                          final rb = btnCtx.findRenderObject() as RenderBox?;
                          final pos = rb != null
                              ? rb.localToGlobal(Offset.zero)
                              : Offset.zero;
                          final h = (m['host'] ?? '').toString().isNotEmpty
                              ? m['host'].toString()
                              : (m['destinationIP'] ?? '').toString();
                          final p = (m['process'] ?? '').toString().isNotEmpty
                              ? m['process'].toString()
                              : (m['processPath'] ?? '')
                                    .toString()
                                    .split(RegExp(r'[/\\]'))
                                    .last;
                          _showRuleMenuAt(
                            pos,
                            host: h,
                            process: p,
                            chain: chain,
                          );
                        },
                      ),
                    ),
                    IconButton(
                      tooltip: tr('Close', '关闭'),
                      icon: const Icon(Icons.close),
                      onPressed: () => Navigator.pop(ctx),
                    ),
                  ],
                ),
              ),
              Flexible(
                child: ListView(
                  shrinkWrap: true,
                  children: [
                    for (final e in fields.entries)
                      ListTile(
                        dense: true,
                        title: Text(e.key),
                        subtitle: SelectableText(e.value),
                        trailing: e.value == '--'
                            ? null
                            : TextButton(
                                onPressed: () async {
                                  await Clipboard.setData(
                                    ClipboardData(text: e.value),
                                  );
                                  notify(tr('Copied to clipboard', '已复制到剪贴板'));
                                },
                                child: Text(tr('Copy', '复制')),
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

  Widget connectionPage() {
    final items = List<Json>.from(connections['connections'] ?? []),
        count = (connections['count'] ?? 0) as int,
        start = (connections['offset'] ?? 0) as int;
    final reverse = settings['connectionReverse'] == true;
    final orders = <(String, String, List<IconData>)>[
      ('Upload Speed', '上传速度', [Icons.upload, Icons.speed]),
      ('Download Speed', '下载速度', [Icons.download, Icons.speed]),
      ('Upload Traffic', '上传流量', [Icons.upload, Icons.signal_cellular_alt]),
      ('Download Traffic', '下载流量', [Icons.download, Icons.signal_cellular_alt]),
      ('Time', '开始时间', [Icons.schedule]),
      ('Destination', '目标地址', [Icons.computer]),
    ];
    return Column(
      children: [
        pageHeader(
          padding: 0,
          child: Column(
            children: [
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 20),
                  child: Row(
                    children: [
                      Text(
                        tr('Connections', '连接'),
                        style: const TextStyle(fontSize: 20),
                      ),
                      const SizedBox(width: 5),
                      Text('($count)', style: const TextStyle(fontSize: 12)),
                      const SizedBox(width: 6),
                      Expanded(
                        child: searchBox(
                          search,
                          tr('Search', '搜索'),
                          25,
                          queryConnections,
                        ),
                      ),
                      const SizedBox(width: 8),
                      stockButton(
                        paused ? tr('Resume', '继续') : tr('Pause', '暂停'),
                        paused
                            ? const Color(0xff139eb9)
                            : const Color(0xfff55d5d),
                        () => repaint(() => paused = !paused),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        '${tr('Total: ', '总计：')}↑${traffic(connections['uploadTotal'] ?? 0)} ↓${traffic(connections['downloadTotal'] ?? 0)}',
                        style: const TextStyle(fontSize: 14),
                      ),
                    ],
                  ),
                ),
              ),
              SizedBox(
                height: 39,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(
                    kCfwPageHPad,
                    0,
                    kCfwPageHPad,
                    8,
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: SingleChildScrollView(
                          scrollDirection: Axis.horizontal,
                          child: Row(
                            children: [
                              for (final order in orders)
                                Padding(
                                  padding: const EdgeInsets.only(right: 5),
                                  child: Tooltip(
                                    message: order.$1 == 'Time'
                                        ? tr('Start Time', '开始时间')
                                        : tr(order.$1, order.$2),
                                    child: Material(
                                      color: order.$1 == sort
                                          ? (reverse
                                                ? const Color(0xff0f6bb1)
                                                : const Color(0xff14bb52))
                                          : const Color(0xffaaaaaa),
                                      borderRadius: BorderRadius.circular(3),
                                      child: InkWell(
                                        onTap: () {
                                          connOffset = 0;
                                          if (connectionScroll.hasClients) {
                                            connectionScroll.jumpTo(0);
                                          }
                                          setting('connectionOrder', order.$1);
                                        },
                                        child: SizedBox(
                                          width: 70,
                                          height: 28,
                                          child: Row(
                                            mainAxisAlignment:
                                                MainAxisAlignment.center,
                                            children: [
                                              for (final glyph in order.$3)
                                                Padding(
                                                  padding:
                                                      const EdgeInsets.symmetric(
                                                        horizontal: 2,
                                                      ),
                                                  child: Icon(
                                                    glyph,
                                                    size: 16,
                                                    color: Colors.white,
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
                      ),
                      const SizedBox(width: 6),
                      stockButton(
                        tr('Close All', '全部关闭'),
                        const Color(0xfff55d5d),
                        () async {
                          filterTimer?.cancel();
                          needle = search.text;
                          if (!await confirm(
                            tr('Close all matching connections?', '关闭所有匹配的连接？'),
                          )) {
                            return;
                          }
                          await operate(
                            () => needle.isEmpty
                                ? api.call('close')
                                : api.call('connection-list', {
                                    'text': needle,
                                    'key': 'close-matches',
                                  }),
                          );
                        },
                        height: 30,
                        size: 15,
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
        Expanded(
          child: count == 0
              ? Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        needle.trim().isNotEmpty
                            ? tr('No matching connections', '没有匹配的连接')
                            : tr('Empty connection list', '暂无连接'),
                        style: const TextStyle(
                          fontSize: 18,
                          color: Colors.grey,
                        ),
                      ),
                      Text(
                        needle.trim().isNotEmpty
                            ? tr(
                                'Try a different filter keyword.',
                                '尝试更换筛选关键词。',
                              )
                            : tr(
                                'Refresh your browser to make requests.',
                                '刷新浏览器即可产生请求。',
                              ),
                        style: const TextStyle(
                          fontSize: 14,
                          color: Colors.grey,
                        ),
                      ),
                    ],
                  ),
                )
              : NotificationListener<ScrollNotification>(
                  onNotification: (event) {
                    final offset = ((event.metrics.pixels / 54).floor() - 12)
                        .clamp(0, count);
                    if ((offset - connOffset).abs() > 12) {
                      connOffset = offset;
                      poll();
                    }
                    return false;
                  },
                  child: ListView.builder(
                    controller: connectionScroll,
                    itemExtent: 54,
                    itemCount: count,
                    itemBuilder: (_, i) {
                      final local = i - start;
                      if (local < 0 || local >= items.length) {
                        return const SizedBox.shrink();
                      }
                      final c = items[local],
                          m = Map<String, dynamic>.from(c['metadata'] ?? {}),
                          chain = List<String>.from(c['chains'] ?? []);
                      final process = (m['process'] ?? '').toString().isNotEmpty
                          ? m['process'].toString()
                          : (m['processPath'] ?? '')
                                .toString()
                                .split(RegExp(r'[/\\]'))
                                .last;
                      final duration = DateTime.tryParse(c['start'] ?? '');
                      final secs = duration == null
                          ? 0
                          : DateTime.now().difference(duration).inSeconds;
                      final chips = [
                        (
                          (m['network'] ?? '').toString().toUpperCase(),
                          const Color(0xffbd8149),
                        ),
                        ((m['type'] ?? '').toString(), const Color(0xffbc9142)),
                        if (settings['connShowProcess'] != false &&
                            process.isNotEmpty)
                          (process, const Color(0xff8b8b00)),
                        if (chain.isNotEmpty &&
                            settings['connChainType'] == 'proxy')
                          (chain.first, const Color(0xc900864c)),
                        if (chain.isNotEmpty &&
                            settings['connChainType'] == 'group')
                          (chain.last, const Color(0xce559834)),
                        if (chain.isNotEmpty &&
                            settings['connChainType'] != 'proxy' &&
                            settings['connChainType'] != 'group') ...[
                          if (chain.length > 1)
                            (chain.last, const Color(0xc900864c)),
                          (chain.first, const Color(0xce559834)),
                        ],
                        (
                          secs < 60
                              ? tr('a few seconds', '几秒钟')
                              : secs < 3600
                              ? (secs ~/ 60).toString() + tr(' min', ' 分钟')
                              : (secs ~/ 3600).toString() + tr(' h', ' 小时'),
                          const Color(0xff428ee4),
                        ),
                        if ((c['uploadSpeed'] ?? 0) > 0 ||
                            (c['downloadSpeed'] ?? 0) > 0)
                          (
                            '↑${traffic(c['uploadSpeed'] ?? 0)}/s ↓${traffic(c['downloadSpeed'] ?? 0)}/s',
                            const Color(0xff4c10ae),
                          ),
                      ];
                      final targetHost = (m['host'] ?? '').toString().isNotEmpty
                          ? m['host'].toString()
                          : (m['destinationIP'] ?? '').toString();
                      return GestureDetector(
                        onSecondaryTapUp: (d) => _showRuleMenuAt(
                          d.globalPosition,
                          host: targetHost,
                          process: process,
                          connId: c['id']?.toString(),
                          chain: chain,
                        ),
                        child: InkWell(
                          onTap: () => connectionDetail(c),
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: kCfwPageHPad,
                            ),
                            decoration: BoxDecoration(
                              border: Border(
                                bottom: BorderSide(
                                  color: Theme.of(nav.currentContext!)
                                      .dividerColor,
                                ),
                              ),
                            ),
                            child: Row(
                              children: [
                                Expanded(
                                  child: Column(
                                    mainAxisAlignment: MainAxisAlignment.center,
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        connectionHost(m),
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(fontSize: 15),
                                      ),
                                      const SizedBox(height: 3),
                                      SingleChildScrollView(
                                        scrollDirection: Axis.horizontal,
                                        child: Row(
                                          children: [
                                            for (final tag in chips)
                                              if (tag.$1.isNotEmpty)
                                                Container(
                                                  padding:
                                                      const EdgeInsets.symmetric(
                                                        horizontal: 4,
                                                        vertical: 1,
                                                      ),
                                                  margin: const EdgeInsets.only(
                                                    right: 5,
                                                  ),
                                                  decoration: BoxDecoration(
                                                    color: tag.$2,
                                                    borderRadius:
                                                        BorderRadius.circular(
                                                          3,
                                                        ),
                                                  ),
                                                  child: Text(
                                                    tag.$1,
                                                    style: const TextStyle(
                                                      color: Colors.white,
                                                      fontSize: 12,
                                                    ),
                                                  ),
                                                ),
                                          ],
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                if (!paused)
                                  IconButton(
                                    tooltip: tr('Close', '关闭'),
                                    icon: const Icon(Icons.block, size: 18),
                                    onPressed: () => operate(
                                      () => api.call('close', {'id': c['id']}),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                ),
        ),
      ],
    );
  }
}
