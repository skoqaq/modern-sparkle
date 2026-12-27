import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../core/app_state.dart';
import '../core/models.dart';
import '../core/protocol.dart';
import '../i18n/strings.dart';
import '../theme/theme.dart';
import '../widgets/cm_widgets.dart';
import 'core_tools_dialogs.dart';

class SettingsView extends StatefulWidget {
  const SettingsView({super.key, required this.app});

  final AppState app;

  @override
  State<SettingsView> createState() => _SettingsViewState();
}

class _SettingsViewState extends State<SettingsView> {
  final _searchCtrl = TextEditingController();
  final _scrollCtrl = ScrollController();
  final Map<String, GlobalKey> _groupKeys = {};
  String _search = '';
  String? _mobileGroupFilter;

  @override
  void dispose() {
    _searchCtrl.dispose();
    _scrollCtrl.dispose();
    super.dispose();
  }

  bool _platformOk(AppState app, Json node) {
    final p = (node['platform'] ?? '').toString();
    if (p.isEmpty) return true;
    if (p == 'desktop') return !app.isAndroid;
    if (p == 'windows') return app.isWindows;
    if (p == 'linux') return app.isLinux;
    return true;
  }

  bool _conditionMet(Json item) {
    final when = (item['when'] ?? '').toString();
    final unless = (item['unless'] ?? '').toString();
    bool eval(String expr) {
      final i = expr.indexOf('=');
      if (i <= 0) return true;
      final current = (widget.app.settings[expr.substring(0, i)] ?? '')
          .toString();
      return current == expr.substring(i + 1);
    }

    if (when.isNotEmpty && !eval(when)) return false;
    if (unless.isNotEmpty && eval(unless)) return false;
    return true;
  }

  bool _itemMatches(Json node, String needle) {
    final label = (node['en'] ?? '').toString();
    final labelZh = (node['zh'] ?? '').toString();
    final key = (node['key'] ?? '').toString();
    return label.toLowerCase().contains(needle) ||
        labelZh.contains(needle) ||
        key.toLowerCase().contains(needle);
  }

  bool _groupMatches(Json group, String needle) {
    if (_itemMatches(group, needle)) return true;
    return (group['items'] as List? ?? const []).any(
      (raw) => _itemMatches(Map<String, dynamic>.from(raw as Map), needle),
    );
  }

  List<Json> visibleGroups(AppState app) {
    final result = <Json>[];
    for (final rawGroup in app.schema) {
      final group = Map<String, dynamic>.from(rawGroup as Map);
      if (!_platformOk(app, group)) continue;
      final items = <Json>[];
      for (final rawItem in (group['items'] as List? ?? const [])) {
        final item = Map<String, dynamic>.from(rawItem as Map);
        if (!_platformOk(app, item)) continue;
        if (!_conditionMet(item)) continue;
        items.add(item);
      }
      if (items.isEmpty) continue;
      group['items'] = items;
      result.add(group);
    }
    return result;
  }

  void _jumpToGroupKey(String key) {
    final ctx = _groupKeys[key]?.currentContext;
    if (ctx != null) {
      Scrollable.ensureVisible(
        ctx,
        duration: const Duration(milliseconds: 220),
        alignment: 0.02,
      );
    }
  }

  Future<void> _editText(AppState app, S s, Json item, String value) async {
    final res = await showCmPrompt(
      context,
      title: _label(app, item),
      initial: value,
      saveLabel: s.t('Save', '保存'),
      cancelLabel: s.t('Cancel', '取消'),
    );
    if (res != null) {
      await app.setSetting((item['key'] ?? '').toString(), res);
    }
  }

  String _numberValue(AppState app, Json item) {
    final value = app.settings[item['key']]?.toString().trim() ?? '';
    return value.isEmpty ? (item['default'] ?? '').toString() : value;
  }

  Future<void> _editNumber(AppState app, S s, Json item) async {
    final key = (item['key'] ?? '').toString();
    final min = (item['min'] as num?)?.toDouble();
    final max = (item['max'] as num?)?.toDouble();
    final unit = (item['unit'] ?? '').toString();
    final res = await showCmPrompt(
      context,
      title: _label(app, item),
      initial: _numberValue(app, item),
      saveLabel: s.t('Save', '保存'),
      cancelLabel: s.t('Cancel', '取消'),
    );
    if (res == null) return;
    final v = num.tryParse(res.trim());
    if (v == null) {
      app.notify(s.t('Enter a valid number', '请输入有效数字'));
      return;
    }
    if ((min != null && v < min) || (max != null && v > max)) {
      app.notify(
        '${s.t('Allowed range', '允许范围')}: $min - $max${unit.isEmpty ? '' : ' $unit'}',
      );
      return;
    }
    await app.setSetting(key, v);
  }

  Future<void> _chooseChoice(AppState app, S s, Json item) async {
    final key = (item['key'] ?? '').toString();
    final options = (item['options'] as List? ?? const [])
        .map((e) => e.toString())
        .toList();
    if (options.isEmpty) return;
    final idx = await showCmChoiceDialog(
      context,
      title: _label(app, item),
      items: options.map(s.displayChoice).toList(),
    );
    if (idx != null) {
      await app.setSetting(key, options[idx]);
    }
  }

  Future<void> _editDocument(AppState app, S s, Json item) async {
    final key = (item['key'] ?? '').toString();
    final res = await editDocumentContent(
      context,
      app,
      title: _label(app, item),
      content: (app.settings[key] ?? '').toString(),
      ext: 'yaml',
      internalOnly: true,
    );
    if (res != null) {
      await app.setSetting(key, res);
    }
  }

  Future<void> _pickFile(AppState app, S s, Json item) async {
    final path = await app.shell.pickAnyFile();
    if (path != null) {
      await app.setSetting((item['key'] ?? '').toString(), path);
    }
  }

  Future<void> _chooseInterface(AppState app, S s, Json item) async {
    final names = await app.shell.listNetworkInterfaceNames();
    if (!mounted) return;
    final idx = await showCmChoiceDialog(
      context,
      title: _label(app, item),
      items: [s.t('Default', '默认'), ...names],
    );
    if (idx != null) {
      await app.setSetting(
        (item['key'] ?? '').toString(),
        idx == 0 ? '' : names[idx - 1],
      );
    }
  }

  Future<void> _editOrder(AppState app, S s, Json item) async {
    const parts = ['icon', 'speed', 'text', 'mode'];
    final current = (app.settings[(item['key'] ?? '').toString()] ?? '')
        .toString()
        .split(RegExp(r'[, ]+'))
        .where((e) => e.isNotEmpty)
        .toSet();
    if (!mounted) return;
    final idx = await showCmChoiceDialog(
      context,
      title: _label(app, item),
      items: [
        ...parts.map((p) {
          final on = current.contains(p);
          return '${on ? '✓' : '✗'} $p';
        }),
      ],
    );
    if (idx == null) return;
    final part = parts[idx];
    if (current.remove(part)) {
      current.remove(part);
    } else {
      current.add(part);
    }
    final ordered = parts.where(current.contains).toList();
    await app.setSetting((item['key'] ?? '').toString(), ordered.join(','));
  }

  Future<void> _runAction(AppState app, S s, Json item) async {
    final key = (item['key'] ?? '').toString();
    switch (key) {
      case 'renew-secret':
        if (await app.renewCoreSecret()) {
          app.notify(s.t('Core secret renewed', '内核密钥已更新'));
        }
      case 'tray-run':
        await app.operate(app.runTrayScript);
      case 'gui-logs':
        await app.operate(() => app.core.openLogs());
      case 'gui-data':
        await app.operate(() => app.core.openFolder());
      case 'folder-path':
        await app.operate(() => app.core.openFolder(key: 'profiles'));
      case 'parser-log':
      case 'actions-log':
        await _showActionLog(
          app,
          s,
          key == 'parser-log'
              ? s.t('Parsers Console Output', '解析器控制台输出')
              : s.t('Actions Console Output', '操作控制台输出'),
          key,
        );
      case 'clear-fakeip':
        await app.operate(() => app.core.clearFakeip());
        app.notify(s.t('FakeIP cache flushed', '已清空 Fake IP 缓存'));
      case 'clear-dns':
        await app.operate(() => app.core.clearDns());
        app.notify(s.t('DNS cache flushed', '已清空 DNS 缓存'));
      default:
        await app.operate(() => app.core.runAction(key: key));
    }
  }

  Future<void> _showActionLog(
    AppState app,
    S s,
    String title,
    String method,
  ) async {
    String text = '';
    await app.operate(() async {
      text =
          (method == 'parser-log'
                  ? await app.core.parserLog()
                  : await app.core.actionsLog())
              .trim();
    });
    if (!mounted) return;
    if (text.isEmpty) {
      app.notify(s.t('No log output yet', '暂无日志输出'));
      return;
    }
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 640, maxHeight: 420),
          child: SingleChildScrollView(child: SelectableText(text)),
        ),
        actions: [
          CmActionButton(
            label: s.t('Close', '关闭'),
            primary: true,
            onPressed: () => Navigator.pop(ctx),
          ),
        ],
      ),
    );
  }

  String _label(AppState app, Json node) {
    final en = (node['en'] ?? '').toString().trim();
    final zh = (node['zh'] ?? '').toString().trim();
    final pick = app.zh ? (zh.isNotEmpty ? zh : en) : (en.isNotEmpty ? en : zh);
    if (pick.isNotEmpty) return pick;
    // Defensive fallback: a schema entry without localized labels (e.g. an
    // engine-side schema regression) must never render the string "null".
    return _humanizeKey((node['key'] ?? '').toString());
  }

  String _humanizeKey(String key) {
    if (key.isEmpty) return key;
    final spaced = key
        .replaceAllMapped(
          RegExp(r'([a-z0-9])([A-Z])'),
          (m) => '${m.group(1)} ${m.group(2)}',
        )
        .replaceAll(RegExp(r'[-_]+'), ' ')
        .trim();
    return spaced.isEmpty ? key : spaced[0].toUpperCase() + spaced.substring(1);
  }

  String _help(AppState app, Json node) =>
      (app.zh ? (node['helpZh'] ?? node['help']) : (node['help'] ?? ''))
          .toString();

  @override
  Widget build(BuildContext context) {
    final app = widget.app;
    final s = S(app.zh);
    final groups = visibleGroups(app);

    return LayoutBuilder(
      builder: (ctx, box) {
        final compact = box.maxWidth < CmTheme.mobileBreakpoint;
        final hPad = compact ? 14.0 : 20.0;
        final showIndex = !compact && !app.isAndroid;

        final filtered = _search.trim().isEmpty
            ? (_mobileGroupFilter == null
                  ? groups
                  : groups
                        .where(
                          (g) =>
                              (g['en'] ?? '').toString() == _mobileGroupFilter,
                        )
                        .toList())
            : groups
                  .where((g) => _groupMatches(g, _search.trim().toLowerCase()))
                  .toList();

        return Column(
          children: [
            CmPageHeader(
              horizontalPadding: hPad,
              child: Row(
                children: [
                  if (!compact) ...[
                    Text(
                      s.t('Settings', '设置'),
                      style: Theme.of(ctx).textTheme.headlineSmall,
                    ),
                    const SizedBox(width: 12),
                  ],
                  Expanded(
                    child: CmSearchField(
                      controller: _searchCtrl,
                      hint: s.t('Filter settings', '筛选设置项'),
                      onChanged: (v) => setState(() => _search = v),
                    ),
                  ),
                ],
              ),
            ),
            if (compact)
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 8,
                ),
                child: Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    _groupChip(null, s.t('All', '全部')),
                    for (final g in groups)
                      _groupChip((g['en'] ?? '').toString(), _label(app, g)),
                  ],
                ),
              ),
            Expanded(
              child: Stack(
                children: [
                  ListView(
                    controller: _scrollCtrl,
                    // Collapsed navigator: 22 wide, 10 inset, 8 gap.
                    padding: EdgeInsets.fromLTRB(
                      hPad,
                      14,
                      showIndex ? 40 : hPad,
                      28,
                    ),
                    children: [
                      Center(
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 740),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              if (filtered.isEmpty)
                                CmEmptyState(
                                  icon: Icons.tune,
                                  title: s.t(
                                    'No matching settings',
                                    '没有匹配的设置项',
                                  ),
                                  subtitle: s.t(
                                    'Clear the filter to see all preference groups.',
                                    '清空筛选条件即可查看全部设置分组。',
                                  ),
                                  actionLabel: s.t('Clear filter', '清空筛选'),
                                  onAction: () {
                                    _searchCtrl.clear();
                                    setState(() {
                                      _search = '';
                                      _mobileGroupFilter = null;
                                    });
                                  },
                                ),
                              for (final group in filtered) ...[
                                _groupCard(app, s, group),
                                const SizedBox(height: 12),
                              ],
                              _footerCard(app, s),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                  if (showIndex)
                    CmSectionNavigator(
                      labels: [for (final g in filtered) _label(app, g)],
                      onSelected: (i) =>
                          _jumpToGroupKey((filtered[i]['en'] ?? '').toString()),
                    ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _groupChip(String? value, String label) {
    final tokens = CmTokens.of(context);
    final selected = _mobileGroupFilter == value;
    return InkWell(
      onTap: () => setState(() => _mobileGroupFilter = value),
      borderRadius: BorderRadius.circular(CmTheme.controlRadius),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        constraints: const BoxConstraints(minHeight: 30),
        decoration: BoxDecoration(
          color: selected ? tokens.accentSignal : tokens.bgSurface,
          borderRadius: BorderRadius.circular(CmTheme.controlRadius),
          border: Border.all(
            color: selected ? tokens.accentSignal : tokens.border,
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 12,
            fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
            color: selected ? tokens.inkOnAccent : tokens.inkPrimary,
          ),
        ),
      ),
    );
  }

  Widget _groupCard(AppState app, S s, Json group) {
    final key = (group['en'] ?? '').toString();
    _groupKeys.putIfAbsent(key, () => GlobalKey());
    final items = (group['items'] as List).cast<Json>();

    return CmSurface(
      key: _groupKeys[key],
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
            child: Text(
              _label(app, group),
              style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
            ),
          ),
          for (final (i, item) in items.indexed) ...[
            if (i > 0) const Divider(height: 1),
            _buildRow(app, s, item, i),
          ],
          const SizedBox(height: 4),
        ],
      ),
    );
  }

  Widget _buildRow(AppState app, S s, Json item, int index) {
    final tokens = CmTokens.of(context);
    final key = (item['key'] ?? '').toString();
    final type = (item['type'] ?? '').toString();
    final label = _label(app, item);
    final help = _help(app, item);
    final value = app.settings[key];

    Widget? trailing;
    switch (type) {
      case 'switch':
        trailing = CmSwitch(
          key: ValueKey('switch:$key'),
          label: label,
          value: value == true,
          onChanged: app.busy ? null : () => app.setSetting(key, value != true),
        );
      case 'text':
        trailing = _ValueLink(
          key: ValueKey('text:$key'),
          text: value == null || value.toString().isEmpty
              ? s.t('Not set', '未设置')
              : value.toString(),
          muted: value == null || value.toString().isEmpty,
          onTap: () => _editText(app, s, item, value?.toString() ?? ''),
        );
      case 'number':
        final number = _numberValue(app, item);
        final unit = (item['unit'] ?? '').toString();
        trailing = _ValueLink(
          key: ValueKey('number:$key'),
          text: number.isEmpty
              ? s.t('Not set', '未设置')
              : '$number $unit'.trimRight(),
          muted: number.isEmpty,
          tabular: true,
          onTap: () => _editNumber(app, s, item),
        );
      case 'choice':
        trailing = _ValueLink(
          key: ValueKey('choice:$key'),
          text: s.displayChoice(value?.toString() ?? ''),
          onTap: () => _chooseChoice(app, s, item),
        );
      case 'document':
        trailing = _ValueLink(
          key: ValueKey('document:$key'),
          text: s.t('Edit', '编辑'),
          onTap: () => _editDocument(app, s, item),
        );
      case 'file':
        trailing = _ValueLink(
          key: ValueKey('file:$key'),
          text: value == null || value.toString().isEmpty
              ? s.t('Choose file', '选择文件')
              : value.toString(),
          muted: value == null || value.toString().isEmpty,
          onTap: () => _pickFile(app, s, item),
        );
      case 'interface':
        trailing = _ValueLink(
          key: ValueKey('interface:$key'),
          text: value == null || value.toString().isEmpty
              ? s.t('Default', '默认')
              : value.toString(),
          muted: value == null || value.toString().isEmpty,
          onTap: () => _chooseInterface(app, s, item),
        );
      case 'order':
        trailing = _ValueLink(
          key: ValueKey('order:$key'),
          text: value == null || value.toString().isEmpty
              ? s.t('Configure', '配置')
              : value.toString(),
          muted: value == null || value.toString().isEmpty,
          onTap: () => _editOrder(app, s, item),
        );
      case 'shortcut':
        if (app.shell.isDesktop) {
          trailing = SizedBox(
            width: 190,
            child: app.shell.buildHotkeyRecorder(
              initialEncodedJson: value?.toString(),
              onRecorded: (encoded) => app.setSetting(key, encoded ?? ''),
            ),
          );
        } else {
          trailing = Text(
            (app.shell.formatHotkeyLabel(value?.toString()) ?? '—'),
            style: CmTheme.tabular(
              TextStyle(fontSize: 12.5, color: tokens.inkMuted),
            ),
          );
        }
      case 'action':
        trailing = _ValueLink(
          key: ValueKey('action:$key'),
          text: s.t('Run', '执行'),
          onTap: () => _runAction(app, s, item),
        );
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 6, 16, 6),
      child: Row(
        children: [
          Expanded(child: Text(label, style: const TextStyle(fontSize: 14))),
          if (help.isNotEmpty)
            Tooltip(
              message: help,
              triggerMode: TooltipTriggerMode.tap,
              child: Padding(
                padding: const EdgeInsets.only(left: 6, right: 2),
                child: Icon(
                  Icons.info_outline,
                  size: 14,
                  color: tokens.inkMuted,
                ),
              ),
            ),
          const SizedBox(width: 10),
          ?trailing,
        ],
      ),
    );
  }

  Widget _footerCard(AppState app, S s) {
    return CmSurface(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
      child: Wrap(
        spacing: 10,
        runSpacing: 8,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          CmActionButton(
            label: s.t('Reset all', '全部重置'),
            danger: true,
            onPressed: () async {
              final ok = await showCmConfirm(
                context,
                message: s.t(
                  'Reset all settings to their default values?',
                  '将全部设置恢复为默认值？',
                ),
                title: s.t('Reset all', '全部重置'),
                confirmLabel: s.t('Reset', '重置'),
                cancelLabel: s.t('Cancel', '取消'),
                danger: true,
              );
              if (ok) await app.resetPreferences();
            },
          ),
          if (app.shell.isDesktop) ...[
            CmActionButton(
              label: s.t('Quit', '退出'),
              onPressed: () => unawaited(app.closeNormally()),
            ),
            CmActionButton(
              label: s.t('Force quit', '强制退出'),
              danger: true,
              onPressed: () => unawaited(app.exitClient()),
            ),
          ],
        ],
      ),
    );
  }
}

class _ValueLink extends StatelessWidget {
  const _ValueLink({
    super.key,
    required this.text,
    required this.onTap,
    this.muted = false,
    this.tabular = false,
  });

  final String text;
  final VoidCallback onTap;
  final bool muted;
  final bool tabular;

  @override
  Widget build(BuildContext context) {
    final tokens = CmTokens.of(context);
    final base = TextStyle(
      fontSize: 13,
      fontWeight: FontWeight.w500,
      color: muted ? tokens.inkMuted : tokens.accentSignal,
    );
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(CmTheme.controlRadius),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            ConstrainedBox(
              constraints: BoxConstraints(
                maxWidth:
                    MediaQuery.sizeOf(context).width < CmTheme.mobileBreakpoint
                    ? 140
                    : 240,
              ),
              child: Text(
                text,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: tabular ? CmTheme.tabular(base) : base,
              ),
            ),
            const SizedBox(width: 3),
            Icon(
              Icons.arrow_forward_ios,
              size: 10,
              color: muted ? tokens.inkMuted : tokens.accentSignal,
            ),
          ],
        ),
      ),
    );
  }
}
