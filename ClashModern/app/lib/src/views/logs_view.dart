import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../core/app_state.dart';
import '../i18n/strings.dart';
import '../theme/theme.dart';
import '../widgets/cm_widgets.dart';
import 'rule_menu_helper.dart';

class LogsView extends StatefulWidget {
  const LogsView({super.key, required this.app, this.hideHeaderTitle = false});

  final AppState app;
  final bool hideHeaderTitle;

  @override
  State<LogsView> createState() => _LogsViewState();
}

class _LogsViewState extends State<LogsView> {
  final _searchCtrl = TextEditingController();
  final _scrollCtrl = ScrollController();
  bool _stickToBottom = true;

  static final _logFields = RegExp(
    r'\b(time|level|msg)=("(?:\\.|[^"\\])*"|[^\s]+)',
  );
  static final _addrRx = RegExp(r'\s-->\s(\S+)');
  static final _protoRx = RegExp(r'^\[(TCP|UDP)\]');

  int _cachedLen = -1;
  String _cachedLast = '';
  String _cachedSearch = '';
  String _cachedLevel = '';
  List<(Map<String, String>, String)> _cachedRows = const [];

  @override
  void initState() {
    super.initState();
    _searchCtrl.text = widget.app.logSearch;
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    _scrollCtrl.dispose();
    super.dispose();
  }

  /// Device logcat dump (core + VPN service tags), ClashMeta-for-Android
  /// logcat-page parity. Android only; the button is hidden elsewhere.
  Future<void> _showDeviceLog(BuildContext ctx, S s) {
    final app = widget.app;
    final tokens = CmTokens.of(ctx);
    final logFuture = app.vpn.getLogcat();
    return showDialog(
      context: ctx,
      builder: (dialogCtx) => AlertDialog(
        title: Text(s.t('Device log', '设备日志')),
        content: SizedBox(
          width: cmDialogContentWidth(dialogCtx, 420),
          height: 420,
          child: FutureBuilder<String>(
            future: logFuture,
            builder: (dialogCtx, snap) {
              final text = snap.hasError
                  ? snap.error.toString()
                  : (snap.hasData && snap.data!.isNotEmpty ? snap.data! : '…');
              return Container(
                decoration: BoxDecoration(
                  color: tokens.inkMuted.withValues(alpha: 0.06),
                  borderRadius: BorderRadius.circular(CmTheme.controlRadius),
                ),
                padding: const EdgeInsets.all(10),
                child: SingleChildScrollView(
                  child: SelectableText(
                    text,
                    style: CmTheme.tabular(
                      TextStyle(fontSize: 11.5, color: tokens.inkPrimary),
                    ),
                  ),
                ),
              );
            },
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogCtx).pop(),
            child: Text(s.t('Close', '关闭')),
          ),
        ],
      ),
    );
  }

  Map<String, String> _parseLog(String line) {
    final obj = <String, String>{};
    for (final m in _logFields.allMatches(line)) {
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

  @override
  Widget build(BuildContext context) {
    final app = widget.app;
    final s = S(app.zh);
    final tokens = CmTokens.of(context);

    final lastLine = app.logs.isEmpty ? '' : app.logs.last;
    if (_cachedLen != app.logs.length ||
        _cachedLast != lastLine ||
        _cachedSearch != app.logSearch ||
        _cachedLevel != app.logLevelFilter) {
      RegExp? pattern;
      if (app.logSearch.isNotEmpty) {
        try {
          pattern = RegExp(app.logSearch, caseSensitive: false);
        } on FormatException {
          pattern = null;
        }
      }
      final next = <(Map<String, String>, String)>[];
      for (final line in app.logs) {
        if (pattern != null && !pattern.hasMatch(line)) continue;
        final parsed = _parseLog(line);
        if (app.logLevelFilter == 'info' && parsed['level'] == 'debug') {
          continue;
        }
        next.add((parsed, line));
      }
      _cachedLen = app.logs.length;
      _cachedLast = lastLine;
      _cachedSearch = app.logSearch;
      _cachedLevel = app.logLevelFilter;
      _cachedRows = next;
    }
    final rows = _cachedRows;

    if (_stickToBottom && rows.isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_scrollCtrl.hasClients && _stickToBottom) {
          _scrollCtrl.jumpTo(_scrollCtrl.position.maxScrollExtent);
        }
      });
    }

    final active = app.connected && !app.logsStopped;
    final mode = (app.settings['mode'] ?? 'rule').toString();

    return LayoutBuilder(
      builder: (ctx, box) {
        final compact = box.maxWidth < CmTheme.mobileBreakpoint;
        final hPad = compact ? 14.0 : 20.0;

        return Column(
          children: [
            CmPageHeader(
              horizontalPadding: hPad,
              height: compact ? 98 : CmTheme.pageHeaderHeight,
              child: compact
                  ? Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: CmSearchField(
                                controller: _searchCtrl,
                                hint: s.t('Regex filter', '正则筛选'),
                                onChanged: app.setLogSearch,
                              ),
                            ),
                            const SizedBox(width: 8),
                            CmSegmentedSelect<String>(
                              value: app.logLevelFilter,
                              items: const ['info', 'debug'],
                              label: (l) => l == 'info'
                                  ? s.t('Info', '常规')
                                  : s.t('Debug', '调试'),
                              onChanged: app.setLogLevelFilter,
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        Wrap(
                          spacing: 6,
                          runSpacing: 6,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            CmPillBadge(
                              label: s.optionLabel(mode),
                              color: tokens.accentSignal,
                            ),
                            CmActionButton(
                              label: s.t('Clear', '清空'),
                              compact: true,
                              onPressed: app.clearLogs,
                            ),
                            CmActionButton(
                              label: active
                                  ? s.t('Stop', '停止')
                                  : s.t('Start', '开始'),
                              compact: true,
                              primary: !active,
                              danger: active,
                              onPressed: app.toggleLogsStopped,
                            ),
                            if (app.isAndroid)
                              CmActionButton(
                                label: s.t('Device log', '设备日志'),
                                compact: true,
                                onPressed: () => _showDeviceLog(ctx, s),
                              ),
                          ],
                        ),
                      ],
                    )
                  : Row(
                      children: [
                        if (!widget.hideHeaderTitle) ...[
                          Text(
                            s.t('Logs', '日志'),
                            style: Theme.of(ctx).textTheme.headlineSmall,
                          ),
                          const SizedBox(width: 10),
                        ],
                        CmPillBadge(
                          label: s.optionLabel(mode),
                          color: tokens.accentSignal,
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: CmSearchField(
                            controller: _searchCtrl,
                            hint: s.t('Regex filter', '正则筛选'),
                            onChanged: app.setLogSearch,
                          ),
                        ),
                        const SizedBox(width: 10),
                        CmSegmentedSelect<String>(
                          value: app.logLevelFilter,
                          items: const ['info', 'debug'],
                          label: (l) => l == 'info'
                              ? s.t('Info', '常规')
                              : s.t('Debug', '调试'),
                          onChanged: app.setLogLevelFilter,
                        ),
                        const SizedBox(width: 10),
                        CmActionButton(
                          label: s.t('Clear', '清空'),
                          compact: true,
                          onPressed: app.clearLogs,
                        ),
                        const SizedBox(width: 6),
                        CmActionButton(
                          label: active
                              ? s.t('Stop', '停止')
                              : s.t('Start', '开始'),
                          compact: true,
                          primary: !active,
                          danger: active,
                          onPressed: app.toggleLogsStopped,
                        ),
                      ],
                    ),
            ),
            Expanded(
              child: rows.isEmpty
                  ? CmEmptyState(
                      icon: Icons.article_outlined,
                      title: s.t('No logs recorded', '暂无日志'),
                      subtitle: s.t(
                        'Generate network traffic or switch log level to debug.',
                        '产生网络请求或将日志级别切换为调试模式即可查看。',
                      ),
                    )
                  : NotificationListener<ScrollNotification>(
                      onNotification: (n) {
                        if (n.metrics.maxScrollExtent > 0) {
                          _stickToBottom =
                              n.metrics.pixels >=
                              n.metrics.maxScrollExtent - 24;
                        }
                        return false;
                      },
                      child: ListView.builder(
                        controller: _scrollCtrl,
                        padding: EdgeInsets.only(
                          bottom: cmMobileScrollBottom(context, 12),
                        ),
                        itemCount: rows.length,
                        itemBuilder: (_, i) {
                          final obj = rows[i].$1;
                          final raw = rows[i].$2;
                          final msg = (obj['msg'] ?? raw).toString();
                          final level = (obj['level'] ?? 'info').toString();
                          final time = (obj['time'] ?? '')
                              .toString()
                              .split('T')
                              .last
                              .split('.')
                              .first;
                          final addr = _addrRx.firstMatch(msg)?.group(1) ?? '';
                          final proto = _protoRx.firstMatch(msg)?.group(1);
                          final addrHost = extractHostFromAddr(addr);
                          final levelColor = switch (level) {
                            'debug' => tokens.caution,
                            'warning' || 'warn' || 'error' => tokens.error,
                            _ => tokens.accentSignal,
                          };

                          return GestureDetector(
                            onSecondaryTapUp: addrHost.isEmpty
                                ? null
                                : (d) => showQuickRuleMenu(
                                    ctx,
                                    app,
                                    globalPos: d.globalPosition,
                                    host: addrHost,
                                  ),
                            onLongPress: addrHost.isEmpty
                                ? null
                                : () => showQuickRuleMenu(
                                    ctx,
                                    app,
                                    host: addrHost,
                                  ),
                            child: InkWell(
                              onTap: addr.isEmpty
                                  ? null
                                  : () async {
                                      await Clipboard.setData(
                                        ClipboardData(text: addr),
                                      );
                                      app.notify(
                                        s.t('Copied to clipboard', '已复制到剪贴板'),
                                      );
                                    },
                              child: Container(
                                padding: EdgeInsets.symmetric(
                                  horizontal: hPad,
                                  vertical: 8,
                                ),
                                decoration: BoxDecoration(
                                  color: tokens.bgSurface,
                                  border: Border(
                                    bottom: BorderSide(color: tokens.border),
                                  ),
                                ),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Row(
                                      children: [
                                        CmPillBadge(
                                          label: proto ?? level,
                                          color: levelColor,
                                        ),
                                        const SizedBox(width: 8),
                                        if (addr.isNotEmpty)
                                          Expanded(
                                            child: Text(
                                              addr,
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: const TextStyle(
                                                fontSize: 13.5,
                                                fontWeight: FontWeight.w500,
                                              ),
                                            ),
                                          )
                                        else
                                          const Spacer(),
                                        Text(
                                          time,
                                          style: CmTheme.tabular(
                                            TextStyle(
                                              fontSize: 11.5,
                                              color: tokens.inkMuted,
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                    const SizedBox(height: 4),
                                    Text(
                                      msg,
                                      style: TextStyle(
                                        fontFamily: 'monospace',
                                        fontSize: 12.5,
                                        height: 1.4,
                                        color: tokens.inkPrimary,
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
