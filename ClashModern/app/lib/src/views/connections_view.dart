import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../core/app_state.dart';
import '../core/models.dart';
import '../core/protocol.dart';
import '../i18n/strings.dart';
import '../theme/theme.dart';
import '../widgets/cm_widgets.dart';
import 'rule_menu_helper.dart';

class ConnectionsView extends StatefulWidget {
  const ConnectionsView({
    super.key,
    required this.app,
    this.hideHeaderTitle = false,
  });

  final AppState app;
  final bool hideHeaderTitle;

  @override
  State<ConnectionsView> createState() => _ConnectionsViewState();
}

class _ConnectionsViewState extends State<ConnectionsView> {
  final _searchCtrl = TextEditingController();
  final _scrollCtrl = ScrollController();
  bool? _cachedZh;
  double? _cachedScale;
  double _cachedOrdersWidth = 0;

  AppState get app => widget.app;

  @override
  void initState() {
    super.initState();
    _searchCtrl.text = widget.app.connSearch;
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    _scrollCtrl.dispose();
    super.dispose();
  }

  String _connHost(Json m) {
    final host = (m['host'] ?? '').toString();
    final dest = host.isEmpty ? (m['destinationIP'] ?? '').toString() : host;
    final port = (m['destinationPort'] ?? '').toString();
    return port.isEmpty ? dest : '$dest:$port';
  }

  /// Estimated width of the six visible sort chips (icon + label + padding),
  /// used to decide between inline chips and the dropdown fallback.
  double _measureOrdersWidth(BuildContext ctx, S s) {
    final scale = MediaQuery.textScalerOf(ctx).scale(1.0);
    if (_cachedZh == s.zh && _cachedScale == scale) {
      return _cachedOrdersWidth;
    }
    const orders = [
      ('Upload Speed', '上传速度'),
      ('Download Speed', '下载速度'),
      ('Upload Traffic', '上传流量'),
      ('Download Traffic', '下载流量'),
      ('Time', '开始时间'),
      ('Destination', '目标地址'),
    ];
    final painter = TextPainter(
      textDirection: Directionality.of(ctx),
      textScaler: MediaQuery.textScalerOf(ctx),
      maxLines: 1,
    );
    final baseStyle = DefaultTextStyle.of(ctx).style;
    var total = 0.0;
    for (final o in orders) {
      painter.text = TextSpan(
        text: s.t(o.$1, o.$2),
        style: baseStyle.copyWith(fontSize: 12),
      );
      painter.layout();
      total += 14 + 4 + painter.width.ceil() + 16 + 2;
    }
    painter.dispose();
    // Active chip also displays a 12px sort-direction icon + 2px gap + padding.
    _cachedOrdersWidth = total + 5 * 6 + 20;
    _cachedZh = s.zh;
    _cachedScale = scale;
    return _cachedOrdersWidth;
  }

  Widget get closeAllButton => CmActionButton(
    label: S(app.zh).t('Close All', '全部关闭'),
    compact: true,
    danger: true,
    onPressed: (app.connections['count'] as num?)?.toInt() == 0
        ? null
        : () async {
            final ctx = context;
            final ok = await showCmConfirm(
              ctx,
              message: S(app.zh)
                  .t('Close all matching connections?', '关闭所有匹配的连接？'),
              confirmLabel: S(app.zh).t('Close All', '全部关闭'),
              cancelLabel: S(app.zh).t('Cancel', '取消'),
              danger: true,
            );
            if (!ok) return;
            await app.operate(() async {
              if (app.connSearch.isEmpty) {
                await app.core.closeConnection();
              } else {
                await app.core.connectionList(
                  text: app.connSearch,
                  key: 'close-matches',
                );
              }
            });
          },
  );

  Future<void> _showDetail(BuildContext context, Json c) async {
    final app = widget.app;
    final s = S(app.zh);
    final tokens = CmTokens.of(context);
    final m = Map<String, dynamic>.from(c['metadata'] as Map? ?? const {});
    final chain = List<String>.from(c['chains'] as List? ?? const []);
    final started = DateTime.tryParse((c['start'] ?? '').toString())?.toLocal();
    String two(int v) => v.toString().padLeft(2, '0');
    final startLabel = started == null
        ? (c['start'] ?? '').toString()
        : '${two(started.month)}-${two(started.day)} ${two(started.hour)}:${two(started.minute)}:${two(started.second)}';
    final upSpd = (c['uploadSpeed'] as num?) ?? 0;
    final dnSpd = (c['downloadSpeed'] as num?) ?? 0;
    final alive = upSpd > 0 || dnSpd > 0 || !app.connPaused;
    final statusLabel = app.connPaused && upSpd == 0 && dnSpd == 0
        ? s.t('Paused', '已暂停')
        : (alive ? s.t('Alive', '活跃') : s.t('Closed', '已关闭'));
    final statusColor = app.connPaused && upSpd == 0 && dnSpd == 0
        ? tokens.inkMuted
        : (alive ? tokens.accentSignal : tokens.error);
    String dash(dynamic v) {
      final t = (v ?? '').toString().trim();
      return t.isEmpty ? '--' : t;
    }

    final fields = <String, String>{
      s.t('Host', '主机'): dash(m['host']),
      s.t('Network', '网络'): dash((m['network'] ?? '').toString().toUpperCase()),
      s.t('Speed', '速度'):
          '↑${formatTraffic(upSpd)}/s  ↓${formatTraffic(dnSpd)}/s',
      s.t(
        'Traffic',
        '流量',
      ): '↑${formatTraffic((c['upload'] as num?) ?? 0)}  ↓${formatTraffic((c['download'] as num?) ?? 0)}',
      s.t(
        'Source',
        '源地址',
      ): '${m['sourceIP'] ?? ''}:${m['sourcePort'] ?? ''} (${m['type'] ?? ''})',
      s.t('Destination', '目标地址'): dash(_connHost(m)),
      s.t('Rule', '规则'): '${dash(c['rule'])} (${dash(c['rulePayload'])})',
      s.t('Process Path', '进程路径'): dash(m['processPath']),
      s.t('Chains', '代理链'): dash(chain.reversed.join(' -> ')),
      s.t('DNS Mode', 'DNS 模式'): dash(m['dnsMode']),
      s.t('Start Time', '开始时间'): dash(startLabel),
    };

    await showDialog<void>(
      context: context,
      builder: (ctx) => Dialog(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 480, maxHeight: 540),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 10,
                ),
                decoration: BoxDecoration(
                  border: Border(bottom: BorderSide(color: tokens.border)),
                ),
                child: Row(
                  children: [
                    Text(
                      s.t('Connection Info', '连接详情'),
                      style: const TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(width: 8),
                    CmPillBadge(label: statusLabel, color: statusColor),
                    const Spacer(),
                    IconButton(
                      tooltip: s.t('Add Rule', '添加规则'),
                      icon: const Icon(Icons.playlist_add, size: 20),
                      onPressed: () {
                        final h = (m['host'] ?? '').toString().isNotEmpty
                            ? m['host'].toString()
                            : (m['destinationIP'] ?? '').toString();
                        final p = (m['process'] ?? '').toString().isNotEmpty
                            ? m['process'].toString()
                            : (m['processPath'] ?? '')
                                  .toString()
                                  .split(RegExp(r'[/\\]'))
                                  .last;
                        showQuickRuleMenu(
                          ctx,
                          app,
                          host: h,
                          process: p,
                          chain: chain,
                        );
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
              Flexible(
                child: ListView(
                  shrinkWrap: true,
                  children: [
                    for (final e in fields.entries)
                      ListTile(
                        dense: true,
                        title: Text(
                          e.key,
                          style: TextStyle(
                            fontSize: 12,
                            color: tokens.inkMuted,
                          ),
                        ),
                        subtitle: SelectableText(
                          e.value,
                          style: CmTheme.tabular(
                            TextStyle(fontSize: 13.5, color: tokens.inkPrimary),
                          ),
                        ),
                        trailing: e.value == '--'
                            ? null
                            : TextButton(
                                onPressed: () async {
                                  await Clipboard.setData(
                                    ClipboardData(text: e.value),
                                  );
                                  app.notify(
                                    s.t('Copied to clipboard', '已复制到剪贴板'),
                                  );
                                },
                                child: Text(s.t('Copy', '复制')),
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

  @override
  Widget build(BuildContext context) {
    final app = widget.app;
    final s = S(app.zh);
    final tokens = CmTokens.of(context);
    final conns = app.connections;
    final items = (conns['connections'] as List? ?? const [])
        .map((e) => Map<String, dynamic>.from(e as Map))
        .toList();
    final count = (conns['count'] as num?)?.toInt() ?? 0;
    final start = (conns['offset'] as num?)?.toInt() ?? 0;
    final reverse = app.settings['connectionReverse'] == true;

    const orders = [
      ('Upload Speed', '上传速度', Icons.upload),
      ('Download Speed', '下载速度', Icons.download),
      ('Upload Traffic', '上传流量', Icons.arrow_circle_up_outlined),
      ('Download Traffic', '下载流量', Icons.arrow_circle_down_outlined),
      ('Time', '开始时间', Icons.schedule),
      ('Destination', '目标地址', Icons.dns_outlined),
    ];

    return LayoutBuilder(
      builder: (ctx, box) {
        final compact = box.maxWidth < CmTheme.mobileBreakpoint;
        final hPad = compact ? 14.0 : 20.0;

        return Column(
          children: [
            CmPageHeader(
              horizontalPadding: hPad,
              height: compact ? 114 : 92,
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Row(
                    children: [
                      if (!widget.hideHeaderTitle) ...[
                        Text(
                          s.t('Connections', '连接'),
                          style: Theme.of(ctx).textTheme.headlineSmall,
                          // Cap the headline so the search field keeps room
                          // at extreme text scales (body text still scales).
                          textScaler: MediaQuery.textScalerOf(ctx)
                              .clamp(maxScaleFactor: 1.4),
                        ),
                        const SizedBox(width: 6),
                      ],
                      CmPillBadge(
                        label: '$count',
                        color: tokens.accentSignal,
                        tabular: true,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: CmSearchField(
                          controller: _searchCtrl,
                          height: 32,
                          hint: s.t('Regex filter', '正则筛选'),
                          onChanged: (v) {
                            if (_scrollCtrl.hasClients) {
                              _scrollCtrl.jumpTo(0);
                            }
                            app.setConnectionSearch(v);
                          },
                        ),
                      ),
                      const SizedBox(width: 8),
                      CmActionButton(
                        label: app.connPaused
                            ? s.t('Resume', '继续')
                            : s.t('Pause', '暂停'),
                        compact: true,
                        primary: app.connPaused,
                        onPressed: () =>
                            app.setConnectionPaused(!app.connPaused),
                      ),
                      if (!compact) ...[
                        const SizedBox(width: 10),
                        Text(
                          '↑ ${formatTraffic((conns['uploadTotal'] as num?) ?? 0)}  ↓ ${formatTraffic((conns['downloadTotal'] as num?) ?? 0)}',
                          style: CmTheme.tabular(
                            TextStyle(fontSize: 12.5, color: tokens.inkMuted),
                          ),
                        ),
                      ],
                    ],
                  ),
                  const SizedBox(height: 8),
                  Builder(
                    builder: (ctx) {
                      // Six sort chips with icons need ~660 logical px; when the
                      // viewport cannot fit them alongside "Close All", fall back
                      // to a dropdown select + explicit reverse toggle so no chip
                      // is ever clipped mid-icon by the scroll viewport.
                      final ordersWidth = _measureOrdersWidth(ctx, s);
                      final sortRowWidth = box.maxWidth - hPad * 2;
                      final useDropdown = ordersWidth > sortRowWidth - 96.0;
                      final sortChipHeight = compact && app.isAndroid
                          ? 44.0
                          : 28.0;
                      final sortChips = Row(
                        children: [
                          for (final o in orders) ...[
                            Padding(
                              padding: const EdgeInsets.only(right: 6),
                              child: InkWell(
                                onTap: () {
                                  if (_scrollCtrl.hasClients) {
                                    _scrollCtrl.jumpTo(0);
                                  }
                                  if (app.connSort == o.$1) {
                                    app.setSetting(
                                      'connectionReverse',
                                      !reverse,
                                    );
                                  } else {
                                    app.setSetting('connectionOrder', o.$1);
                                  }
                                },
                                borderRadius: BorderRadius.circular(
                                  CmTheme.controlRadius,
                                ),
                                child: Container(
                                  height: sortChipHeight,
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 8,
                                  ),
                                  decoration: BoxDecoration(
                                    color: o.$1 == app.connSort
                                        ? tokens.accentSignal.withValues(
                                            alpha: 0.14,
                                          )
                                        : tokens.bgSurface,
                                    borderRadius: BorderRadius.circular(
                                      CmTheme.controlRadius,
                                    ),
                                    border: Border.all(
                                      color: o.$1 == app.connSort
                                          ? tokens.accentSignal
                                          : tokens.border,
                                    ),
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Icon(
                                        o.$3,
                                        size: 14,
                                        color: o.$1 == app.connSort
                                            ? tokens.accentSignal
                                            : tokens.inkMuted,
                                      ),
                                      const SizedBox(width: 4),
                                      Text(
                                        s.t(o.$1, o.$2),
                                        style: TextStyle(
                                          fontSize: 12,
                                          fontWeight: o.$1 == app.connSort
                                              ? FontWeight.w600
                                              : FontWeight.w400,
                                          color: o.$1 == app.connSort
                                              ? tokens.accentSignal
                                              : tokens.inkPrimary,
                                        ),
                                      ),
                                      if (o.$1 == app.connSort) ...[
                                        const SizedBox(width: 2),
                                        Icon(
                                          reverse
                                              ? Icons.arrow_upward
                                              : Icons.arrow_downward,
                                          size: 12,
                                          color: tokens.accentSignal,
                                        ),
                                      ],
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ],
                      );
                      if (!useDropdown) {
                        return Row(
                          children: [
                            Expanded(
                              child: SingleChildScrollView(
                                scrollDirection: Axis.horizontal,
                                child: sortChips,
                              ),
                            ),
                            const SizedBox(width: 8),
                            closeAllButton,
                          ],
                        );
                      }
                      final sortSelect = CmSegmentedSelect<String>(
                        value: app.connSort,
                        items: [for (final o in orders) o.$1],
                        height: compact ? 44 : 32,
                        label: (v) {
                          final o = orders.firstWhere(
                            (o) => o.$1 == v,
                            orElse: () => orders.first,
                          );
                          return s.t(o.$1, o.$2);
                        },
                        dropdown: true,
                        onChanged: (v) {
                          if (_scrollCtrl.hasClients) {
                            _scrollCtrl.jumpTo(0);
                          }
                          app.setSetting('connectionOrder', v);
                        },
                      );
                      final reverseToggle = Tooltip(
                        message: reverse
                            ? s.t('Ascending', '升序')
                            : s.t('Descending', '降序'),
                        child: InkWell(
                          onTap: () =>
                              app.setSetting('connectionReverse', !reverse),
                          borderRadius: BorderRadius.circular(
                            CmTheme.controlRadius,
                          ),
                          child: Container(
                            height: compact ? 44 : 32,
                            width: compact ? 44 : 32,
                            decoration: BoxDecoration(
                              color: tokens.bgSurface,
                              borderRadius: BorderRadius.circular(
                                CmTheme.controlRadius,
                              ),
                              border: Border.all(color: tokens.border),
                            ),
                            child: Icon(
                              reverse
                                  ? Icons.arrow_upward
                                  : Icons.arrow_downward,
                              size: 15,
                              color: reverse
                                  ? tokens.accentSignal
                                  : tokens.inkMuted,
                            ),
                          ),
                        ),
                      );
                      // On small phones at large text scales the dropdown
                      // cannot share one row with close-all; scroll
                      // horizontally instead of clipping.
                      if (sortRowWidth <
                          340 * MediaQuery.textScalerOf(ctx).scale(1.0)) {
                        return SingleChildScrollView(
                          scrollDirection: Axis.horizontal,
                          clipBehavior: Clip.none,
                          child: Row(
                            children: [
                              sortSelect,
                              const SizedBox(width: 6),
                              reverseToggle,
                              const SizedBox(width: 8),
                              closeAllButton,
                            ],
                          ),
                        );
                      }
                      return Row(
                        children: [
                          Flexible(child: sortSelect),
                          const SizedBox(width: 6),
                          reverseToggle,
                          const Spacer(),
                          closeAllButton,
                        ],
                      );
                    },
                  ),
                ],
              ),
            ),
            Expanded(
              child: count == 0
                  ? CmEmptyState(
                      icon: Icons.cable_outlined,
                      title: app.connSearch.trim().isNotEmpty
                          ? s.t('No matching connections', '没有匹配的连接')
                          : s.t('No active connections', '暂无活跃连接'),
                      subtitle: app.connSearch.trim().isNotEmpty
                          ? s.t(
                              'Try a different regex or clear the filter.',
                              '尝试更换关键词或清空筛选条件。',
                            )
                          : s.t(
                              'Generate network traffic to inspect live connections.',
                              '发起网络请求即可实时查看活跃连接。',
                            ),
                      actionLabel: app.connSearch.trim().isNotEmpty
                          ? s.t('Clear filter', '清空筛选')
                          : null,
                      onAction: app.connSearch.trim().isNotEmpty
                          ? () {
                              _searchCtrl.clear();
                              app.setConnectionSearch('');
                            }
                          : null,
                    )
                  : NotificationListener<ScrollNotification>(
                      onNotification: (event) {
                        final offset =
                            ((event.metrics.pixels / 54).floor() - 12).clamp(
                              0,
                              count,
                            );
                        if ((offset - app.connOffset).abs() > 12) {
                          app.setConnectionOffset(offset);
                        }
                        return false;
                      },
                      child: ListView.builder(
                        controller: _scrollCtrl,
                        padding: EdgeInsets.only(
                          bottom: cmMobileScrollBottom(context, 12),
                        ),
                        itemExtent: MediaQuery.textScalerOf(context).scale(54),
                        itemCount: count,
                        itemBuilder: (_, i) {
                          final local = i - start;
                          if (local < 0 || local >= items.length) {
                            return const SizedBox.shrink();
                          }
                          final c = items[local];
                          final m = Map<String, dynamic>.from(
                            c['metadata'] as Map? ?? const {},
                          );
                          final chain = List<String>.from(
                            c['chains'] as List? ?? const [],
                          );
                          final process =
                              (m['process'] ?? '').toString().isNotEmpty
                              ? m['process'].toString()
                              : (m['processPath'] ?? '')
                                    .toString()
                                    .split(RegExp(r'[/\\]'))
                                    .last;
                          final targetHost =
                              (m['host'] ?? '').toString().isNotEmpty
                              ? m['host'].toString()
                              : (m['destinationIP'] ?? '').toString();
                          final upSpd = (c['uploadSpeed'] as num?) ?? 0;
                          final dnSpd = (c['downloadSpeed'] as num?) ?? 0;

                          return GestureDetector(
                            onSecondaryTapUp: (d) => showQuickRuleMenu(
                              ctx,
                              app,
                              globalPos: d.globalPosition,
                              host: targetHost,
                              process: process,
                              connId: c['id']?.toString(),
                              chain: chain,
                            ),
                            onLongPress: () => showQuickRuleMenu(
                              ctx,
                              app,
                              host: targetHost,
                              process: process,
                              connId: c['id']?.toString(),
                              chain: chain,
                            ),
                            child: InkWell(
                              onTap: () => _showDetail(ctx, c),
                              child: Container(
                                padding: EdgeInsets.symmetric(horizontal: hPad),
                                decoration: BoxDecoration(
                                  color: tokens.bgSurface,
                                  border: Border(
                                    bottom: BorderSide(color: tokens.border),
                                  ),
                                ),
                                child: Row(
                                  children: [
                                    Expanded(
                                      child: Column(
                                        mainAxisAlignment:
                                            MainAxisAlignment.center,
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Text(
                                            _connHost(m),
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: const TextStyle(
                                              fontSize: 13.5,
                                              fontWeight: FontWeight.w500,
                                            ),
                                          ),
                                          const SizedBox(height: 3),
                                          FittedBox(
                                            fit: BoxFit.scaleDown,
                                            child: Row(
                                              children: [
                                                CmPillBadge(
                                                  label: (m['network'] ?? '')
                                                      .toString()
                                                      .toUpperCase(),
                                                  maxTextScale: 1.4,
                                                ),
                                                const SizedBox(width: 5),
                                                if (app.settings['connShowProcess'] !=
                                                        false &&
                                                    process.isNotEmpty) ...[
                                                  CmPillBadge(label: process),
                                                  const SizedBox(width: 5),
                                                ],
                                                if (chain.isNotEmpty)
                                                  CmPillBadge(
                                                    label: chain.first,
                                                    color: tokens.accentSignal,
                                                  ),
                                              ],
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                    const SizedBox(width: 8),
                                    FittedBox(
                                      fit: BoxFit.scaleDown,
                                      alignment: Alignment.centerRight,
                                      child: Column(
                                        mainAxisAlignment:
                                            MainAxisAlignment.center,
                                        crossAxisAlignment:
                                            CrossAxisAlignment.end,
                                        children: [
                                          Text(
                                            '↑ ${formatTraffic(upSpd)}/s',
                                            textScaler: MediaQuery.textScalerOf(
                                              context,
                                            ).clamp(maxScaleFactor: 1.4),
                                            style: CmTheme.tabular(
                                              TextStyle(
                                                fontSize: 11.5,
                                                color: tokens.inkMuted,
                                              ),
                                            ),
                                          ),
                                          Text(
                                            '↓ ${formatTraffic(dnSpd)}/s',
                                            textScaler: MediaQuery.textScalerOf(
                                              context,
                                            ).clamp(maxScaleFactor: 1.4),
                                            style: CmTheme.tabular(
                                              TextStyle(
                                                fontSize: 11.5,
                                                color: tokens.inkPrimary,
                                              ),
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                    if (!app.connPaused)
                                      IconButton(
                                        tooltip: s.t('Close', '关闭'),
                                        icon: Icon(
                                          Icons.close,
                                          size: 16,
                                          color: tokens.inkMuted,
                                        ),
                                        onPressed: () => app.operate(
                                          () => app.core.closeConnection(
                                            id: c['id']?.toString(),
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
                    ),
            ),
          ],
        );
      },
    );
  }
}
