import 'package:material_ui/material_ui.dart';

import '../core/models.dart';
import '../i18n/strings.dart';
import '../theme/theme.dart';
import '../widgets/cm_widgets.dart';

typedef _DraggedProxy = ({
  String name,
  List<dynamic> source,
  int index,
  bool member,
});

List<String> _splitRuleParts(String raw) {
  final parts = <String>[];
  var depth = 0;
  var start = 0;
  for (var i = 0; i < raw.length; i++) {
    switch (raw[i]) {
      case '(':
        depth++;
      case ')':
        if (depth > 0) depth--;
      case ',':
        if (depth == 0) {
          parts.add(raw.substring(start, i).trim());
          start = i + 1;
        }
    }
  }
  parts.add(raw.substring(start).trim());
  return parts;
}

class ProfileEditorView extends StatefulWidget {
  const ProfileEditorView({
    super.key,
    required this.model,
    required this.rulesView,
    required this.zh,
    required this.onSave,
    required this.onCancel,
    required this.onRefreshProvider,
  });

  final Json model;
  final bool rulesView;
  final bool zh;
  final Future<void> Function(Json changes) onSave;
  final VoidCallback onCancel;
  final Future<void> Function(String name) onRefreshProvider;

  @override
  State<ProfileEditorView> createState() => _ProfileEditorViewState();
}

class _ProfileEditorViewState extends State<ProfileEditorView> {
  List<dynamic> get nodes =>
      (widget.model['proxies'] ??= <dynamic>[]) as List<dynamic>;
  List<dynamic> get groups =>
      (widget.model['proxy-groups'] ??= <dynamic>[]) as List<dynamic>;
  List<dynamic> get rules =>
      (widget.model['rules'] ??= <dynamic>[]) as List<dynamic>;

  String _search = '';
  String _error = '';
  bool _saving = false;

  Future<void> _save() async {
    if (_saving) return;
    setState(() {
      _saving = true;
      _error = '';
    });
    try {
      await widget.onSave({
        for (final k in ['proxies', 'proxy-groups', 'rules'])
          k: widget.model[k],
      });
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _addRuleDialog() async {
    final s = S(widget.zh);
    const types = [
      'DOMAIN-SUFFIX',
      'DOMAIN',
      'DOMAIN-KEYWORD',
      'IP-CIDR',
      'SRC-IP-CIDR',
      'GEOIP',
      'PROCESS-NAME',
      'DST-PORT',
      'SRC-PORT',
      'MATCH',
    ];
    final policies = <String>{
      'DIRECT',
      'REJECT',
      for (final g in [...groups, ...nodes]) (g['name'] ?? '').toString(),
    }.where((e) => e.isNotEmpty).toList();

    var type = 'DOMAIN-SUFFIX';
    var policy = policies.first;
    var content = '';

    final created = await showDialog<String>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, refresh) => AlertDialog(
          title: Text(s.t('Add rule', '添加规则')),
          content: SizedBox(
            width: 440,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (type != 'MATCH')
                    TextField(
                      autofocus: true,
                      decoration: InputDecoration(
                        hintText: s.t('Content (e.g. google.com)', '内容'),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(
                            CmTheme.controlRadius,
                          ),
                        ),
                      ),
                      onChanged: (v) => refresh(() => content = v),
                    ),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final t in types)
                        ChoiceChip(
                          label: Text(t, style: const TextStyle(fontSize: 12)),
                          selected: t == type,
                          onSelected: (_) => refresh(() => type = t),
                        ),
                    ],
                  ),
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 8),
                    child: Divider(),
                  ),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final p in policies)
                        ChoiceChip(
                          label: Text(p, style: const TextStyle(fontSize: 12)),
                          selected: p == policy,
                          onSelected: (_) => refresh(() => policy = p),
                        ),
                    ],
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
              label: s.t('Add', '添加'),
              primary: true,
              onPressed: (type != 'MATCH' && content.trim().isEmpty)
                  ? null
                  : () => Navigator.pop(
                      ctx,
                      [
                        type,
                        if (type != 'MATCH') content.trim(),
                        policy,
                      ].join(','),
                    ),
            ),
          ],
        ),
      ),
    );
    if (created != null && mounted) {
      setState(() => rules.insert(0, created));
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = S(widget.zh);
    final tokens = CmTokens.of(context);
    final isRules = widget.rulesView;

    return Column(
      children: [
        CmPageHeader(
          child: Row(
            children: [
              Expanded(
                child: Text(
                  isRules
                      ? (widget.zh
                            ? '前 100 条匹配规则（${rules.length}）'
                            : 'Top 100 matching rules (${rules.length})')
                      : s.t('Drag to sort or add to groups', '拖动即可排序或拖入右侧代理组'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              if (isRules) ...[
                CmActionButton(
                  label: s.t('Add', '添加'),
                  compact: true,
                  icon: Icons.add,
                  onPressed: _addRuleDialog,
                ),
                const SizedBox(width: 8),
              ],
              CmActionButton(
                label: s.t('Save', '保存'),
                primary: true,
                compact: true,
                onPressed: _saving ? null : _save,
              ),
              const SizedBox(width: 8),
              CmActionButton(
                label: s.t('Cancel', '取消'),
                compact: true,
                onPressed: widget.onCancel,
              ),
            ],
          ),
        ),
        if (_error.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 0),
            child: SelectableText(
              _error,
              style: TextStyle(fontSize: 13, color: tokens.error),
            ),
          ),
        Expanded(
          child: isRules
              ? _buildRulesEditor(s, tokens)
              : _buildProxiesEditor(s, tokens),
        ),
      ],
    );
  }

  Widget _buildRulesEditor(S s, CmTokens tokens) {
    final needle = _search.toLowerCase();
    final indices = [
      for (final (i, r) in rules.indexed)
        if (r.toString().toLowerCase().contains(needle)) i,
    ].take(100).toList();

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 10, 20, 8),
          child: TextField(
            decoration: InputDecoration(
              isDense: true,
              hintText: s.t('Filter by keywords', '输入关键词筛选'),
              prefixIcon: Icon(Icons.search, size: 16, color: tokens.inkMuted),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(CmTheme.controlRadius),
              ),
            ),
            onChanged: (v) => setState(() => _search = v),
          ),
        ),
        Expanded(
          child: indices.isEmpty
              ? CmEmptyState(
                  icon: Icons.rule,
                  title: s.t('No matching rules', '无匹配规则'),
                  subtitle: s.t(
                    'Add a rule or adjust your filter.',
                    '添加规则或调整筛选关键词。',
                  ),
                )
              : ListView.builder(
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
                  itemCount: indices.length,
                  itemBuilder: (_, idx) {
                    final index = indices[idx];
                    final raw = rules[index].toString();
                    final parts = _splitRuleParts(raw);
                    final type = parts.first;
                    final targetIdx = type == 'MATCH' ? 1 : 2;
                    final payload = targetIdx == 2 && parts.length > 1
                        ? parts[1]
                        : '';
                    final policy = parts.length > targetIdx
                        ? parts[targetIdx]
                        : '';
                    return Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 8,
                      ),
                      decoration: BoxDecoration(
                        color: tokens.bgSurface,
                        border: Border(
                          bottom: BorderSide(color: tokens.border),
                        ),
                      ),
                      child: Row(
                        children: [
                          Expanded(
                            child: InkWell(
                              onTap: type == 'RULE-SET'
                                  ? () async {
                                      try {
                                        await widget.onRefreshProvider(payload);
                                      } catch (e) {
                                        if (mounted) {
                                          setState(() => _error = e.toString());
                                        }
                                      }
                                    }
                                  : null,
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    payload.isEmpty ? type : payload,
                                    style: const TextStyle(fontSize: 14),
                                  ),
                                  Text(
                                    type,
                                    style: TextStyle(
                                      fontSize: 11.5,
                                      color: tokens.inkMuted,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                          ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 120),
                            child: CmPillBadge(
                              label: policy,
                              color: tokens.accentSignal,
                            ),
                          ),
                          const SizedBox(width: 6),
                          IconButton(
                            tooltip: s.t('Move to top', '移至顶部'),
                            icon: const Icon(Icons.north, size: 16),
                            constraints: const BoxConstraints.tightFor(
                              width: 28,
                              height: 28,
                            ),
                            padding: EdgeInsets.zero,
                            onPressed: () => setState(() {
                              final item = rules.removeAt(index);
                              rules.insert(0, item);
                            }),
                          ),
                          IconButton(
                            tooltip: s.t('Move to bottom', '移至底部'),
                            icon: const Icon(Icons.south, size: 16),
                            constraints: const BoxConstraints.tightFor(
                              width: 28,
                              height: 28,
                            ),
                            padding: EdgeInsets.zero,
                            onPressed: () => setState(() {
                              final item = rules.removeAt(index);
                              rules.add(item);
                            }),
                          ),
                          IconButton(
                            tooltip: s.t('Delete', '删除'),
                            icon: Icon(
                              Icons.delete_outline,
                              size: 16,
                              color: tokens.error,
                            ),
                            constraints: const BoxConstraints.tightFor(
                              width: 28,
                              height: 28,
                            ),
                            padding: EdgeInsets.zero,
                            onPressed: () =>
                                setState(() => rules.removeAt(index)),
                          ),
                        ],
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }

  void _renameReferences(String oldName, String newName) {
    for (final g in groups) {
      final list = g['proxies'];
      if (list is List) {
        for (var i = 0; i < list.length; i++) {
          if (list[i] == oldName) list[i] = newName;
        }
      }
    }
    for (var i = 0; i < rules.length; i++) {
      final parts = _splitRuleParts(rules[i].toString());
      final idx = parts.first == 'MATCH' ? 1 : 2;
      if (parts.length > idx && parts[idx] == oldName) {
        parts[idx] = newName;
        rules[i] = parts.join(',');
      }
    }
  }

  Future<void> _editItem(bool isGroup, [Json? old]) async {
    final updated = await showDialog<Json>(
      context: context,
      builder: (_) => _ProxyItemFormDialog(
        isGroup: isGroup,
        existing: old,
        zh: widget.zh,
        takenNames: {
          'DIRECT',
          'REJECT',
          for (final n in [...nodes, ...groups])
            if (!identical(n, old)) (n['name'] ?? '').toString(),
        },
      ),
    );
    if (updated == null || !mounted) return;
    final list = isGroup ? groups : nodes;
    setState(() {
      if (old == null) {
        list.add(updated);
      } else {
        final i = list.indexOf(old);
        if (i >= 0) {
          if (old['name'] != updated['name']) {
            _renameReferences(
              old['name'].toString(),
              updated['name'].toString(),
            );
          }
          list[i] = updated;
        }
      }
    });
  }

  void _dropProxy(
    _DraggedProxy item,
    List<dynamic> target,
    int position,
    bool members,
  ) {
    if (!members && !identical(item.source, target)) return;
    if (members &&
        !identical(item.source, target) &&
        target.contains(item.name)) {
      return;
    }
    setState(() {
      dynamic value = item.name;
      if (identical(item.source, target) || item.member) {
        value = item.source.removeAt(item.index);
        if (identical(item.source, target) && item.index < position) {
          position--;
        }
      }
      target.insert(position.clamp(0, target.length), value);
    });
  }

  Future<void> _addToGroupDialog(String name) async {
    final s = S(widget.zh);
    if (groups.isEmpty) return;
    final picked = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(s.t('Add to group', '添加到分组')),
        content: SizedBox(
          width: 320,
          child: ListView(
            shrinkWrap: true,
            children: [
              for (final g in groups)
                if (g is Map && g['name'].toString() != name)
                  ListTile(
                    dense: true,
                    title: Text(g['name'].toString()),
                    subtitle: Text((g['type'] ?? '').toString()),
                    onTap: () => Navigator.pop(ctx, g as Map<String, dynamic>),
                  ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(s.t('Cancel', '取消')),
          ),
        ],
      ),
    );
    if (picked == null || !mounted) return;
    final members = (picked['proxies'] ??= <dynamic>[]) as List<dynamic>;
    if (!members.contains(name)) {
      setState(() => members.add(name));
    }
  }

  Widget _buildProxiesEditor(S s, CmTokens tokens) {
    Widget chipRow(
      String name, {
      required bool memberStyle,
      VoidCallback? onTap,
      VoidCallback? onAddToGroup,
      VoidCallback? onDelete,
    }) => Container(
      height: 36,
      padding: const EdgeInsets.only(left: 10, right: 4),
      decoration: BoxDecoration(
        color: tokens.bgSurface,
        borderRadius: BorderRadius.circular(CmTheme.controlRadius),
        border: Border.all(
          color: memberStyle
              ? tokens.accentSignal.withValues(alpha: 0.6)
              : tokens.border,
        ),
      ),
      child: InkWell(
        onTap: onTap,
        child: Row(
          children: [
            Expanded(
              child: Text(
                name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 13.5),
              ),
            ),
            if (onAddToGroup != null)
              IconButton(
                tooltip: s.t('Add to group', '添加到分组'),
                icon: Icon(
                  Icons.playlist_add,
                  size: 16,
                  color: tokens.inkMuted,
                ),
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints.tightFor(
                  width: 28,
                  height: 28,
                ),
                onPressed: onAddToGroup,
              ),
            if (onDelete != null)
              IconButton(
                tooltip: s.t('Delete', '删除'),
                icon: Icon(Icons.delete_outline, size: 16, color: tokens.error),
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints.tightFor(
                  width: 28,
                  height: 28,
                ),
                onPressed: onDelete,
              ),
          ],
        ),
      ),
    );

    Widget dragWrap(_DraggedProxy item, Widget child) =>
        Draggable<_DraggedProxy>(
          data: item,
          feedback: Material(
            color: Colors.transparent,
            child: SizedBox(
              width: 180,
              child: chipRow(item.name, memberStyle: item.member),
            ),
          ),
          child: child,
        );

    Widget dropZone(
      List<dynamic> target,
      int index,
      bool members,
      Widget child, {
      String? groupName,
    }) => DragTarget<_DraggedProxy>(
      onWillAcceptWithDetails: (d) =>
          (members || identical(d.data.source, target)) &&
          d.data.name != groupName,
      onAcceptWithDetails: (d) => _dropProxy(d.data, target, index, members),
      builder: (_, candidates, _) => DecoratedBox(
        decoration: BoxDecoration(
          border: Border(
            top: BorderSide(
              width: 2,
              color: candidates.isEmpty
                  ? Colors.transparent
                  : tokens.accentSignal,
            ),
          ),
        ),
        child: child,
      ),
    );

    final leftPane = ListView(
      padding: const EdgeInsets.all(14),
      children: [
        Text(
          s.t('Special Proxies', '特殊代理'),
          style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
        ),
        const SizedBox(height: 6),
        for (final special in ['DIRECT', 'REJECT'])
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: dragWrap((
              name: special,
              source: const [],
              index: 0,
              member: false,
            ), chipRow(special, memberStyle: false)),
          ),
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(
              child: Text(
                s.t('Proxy Groups', '代理组'),
                style: const TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            CmActionButton(
              label: s.t('Add', '添加'),
              compact: true,
              onPressed: () => _editItem(true),
            ),
          ],
        ),
        const SizedBox(height: 6),
        for (final (i, g) in groups.indexed)
          dropZone(
            groups,
            i,
            false,
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: dragWrap(
                (
                  name: g['name'].toString(),
                  source: groups,
                  index: i,
                  member: false,
                ),
                chipRow(
                  g['name'].toString(),
                  memberStyle: false,
                  onTap: () => _editItem(true, g as Json),
                  onAddToGroup: groups.length > 1
                      ? () => _addToGroupDialog(g['name'].toString())
                      : null,
                  onDelete: () => setState(() {
                    final removed = groups.removeAt(i);
                    for (final grp in groups) {
                      (grp['proxies'] as List?)?.removeWhere(
                        (n) => n == removed['name'],
                      );
                    }
                  }),
                ),
              ),
            ),
          ),
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(
              child: Text(
                s.t('Proxies', '代理'),
                style: const TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            CmActionButton(
              label: s.t('Add', '添加'),
              compact: true,
              onPressed: () => _editItem(false),
            ),
          ],
        ),
        const SizedBox(height: 6),
        for (final (i, n) in nodes.indexed)
          dropZone(
            nodes,
            i,
            false,
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: dragWrap(
                (
                  name: n['name'].toString(),
                  source: nodes,
                  index: i,
                  member: false,
                ),
                chipRow(
                  n['name'].toString(),
                  memberStyle: false,
                  onTap: () => _editItem(false, n as Json),
                  onAddToGroup: groups.isNotEmpty
                      ? () => _addToGroupDialog(n['name'].toString())
                      : null,
                  onDelete: () => setState(() {
                    final removed = nodes.removeAt(i);
                    for (final grp in groups) {
                      (grp['proxies'] as List?)?.removeWhere(
                        (x) => x == removed['name'],
                      );
                    }
                  }),
                ),
              ),
            ),
          ),
      ],
    );

    final rightPane = ListView(
      padding: const EdgeInsets.all(14),
      children: [
        for (final g in groups) ...[
          Row(
            children: [
              Expanded(
                child: Text(
                  g['name'].toString(),
                  style: const TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              CmPillBadge(label: (g['type'] ?? '').toString()),
            ],
          ),
          const SizedBox(height: 6),
          () {
            final members = (g['proxies'] ??= <dynamic>[]) as List<dynamic>;
            return Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final (i, m) in members.indexed)
                  dropZone(
                    members,
                    i,
                    true,
                    groupName: g['name'].toString(),
                    Padding(
                      padding: const EdgeInsets.only(bottom: 6),
                      child: dragWrap(
                        (
                          name: m.toString(),
                          source: members,
                          index: i,
                          member: true,
                        ),
                        chipRow(
                          m.toString(),
                          memberStyle: true,
                          onDelete: () => setState(() => members.removeAt(i)),
                        ),
                      ),
                    ),
                  ),
                dropZone(
                  members,
                  members.length,
                  true,
                  groupName: g['name'].toString(),
                  const SizedBox(height: 16, width: double.infinity),
                ),
              ],
            );
          }(),
        ],
      ],
    );

    return LayoutBuilder(
      builder: (_, box) {
        if (box.maxWidth < CmTheme.mobileBreakpoint) {
          return DefaultTabController(
            length: 2,
            child: Column(
              children: [
                TabBar(
                  tabs: [
                    Tab(text: s.t('Pool', '节点池')),
                    Tab(text: s.t('Groups', '分组编排')),
                  ],
                ),
                Expanded(child: TabBarView(children: [leftPane, rightPane])),
              ],
            ),
          );
        }
        return Row(
          children: [
            Expanded(child: leftPane),
            const VerticalDivider(width: 1),
            Expanded(child: rightPane),
          ],
        );
      },
    );
  }
}

class _ProxyItemFormDialog extends StatefulWidget {
  const _ProxyItemFormDialog({
    required this.isGroup,
    required this.existing,
    required this.zh,
    required this.takenNames,
  });

  final bool isGroup;
  final Json? existing;
  final bool zh;
  final Set<String> takenNames;

  @override
  State<_ProxyItemFormDialog> createState() => _ProxyItemFormDialogState();
}

class _ProxyItemFormDialogState extends State<_ProxyItemFormDialog> {
  late final Json data;
  String error = '';

  @override
  void initState() {
    super.initState();
    data = {...?widget.existing};
    data['type'] ??= widget.isGroup ? 'select' : 'ss';
  }

  void _submit() {
    final s = S(widget.zh);
    final name = (data['name'] ?? '').toString().trim();
    if (name.isEmpty || widget.takenNames.contains(name)) {
      setState(() => error = s.t('Enter a unique name.', '请输入未使用的名称。'));
      return;
    }
    final result = Json.from(data)..['name'] = name;
    if (widget.isGroup) {
      if (widget.existing == null) result['proxies'] = <dynamic>[];
      if (data['type'] != 'select') {
        final interval = int.tryParse('${data['interval'] ?? 600}');
        final uri = Uri.tryParse(
          (data['url'] ?? 'http://www.gstatic.com/generate_204').toString(),
        );
        if (interval == null ||
            interval < 1 ||
            uri == null ||
            !['http', 'https'].contains(uri.scheme) ||
            uri.host.isEmpty) {
          setState(
            () => error = s.t('Check the URL and interval.', '请检查测速网址和间隔。'),
          );
          return;
        }
        result['url'] = uri.toString();
        result['interval'] = interval;
      }
    } else {
      final port = int.tryParse('${data['port'] ?? ''}');
      if ((data['server'] ?? '').toString().trim().isEmpty ||
          port == null ||
          port < 1 ||
          port > 65535) {
        setState(() => error = s.t('Check the server and port.', '请检查服务器和端口。'));
        return;
      }
      result['port'] = port;
    }
    Navigator.pop(context, result);
  }

  @override
  Widget build(BuildContext context) {
    final s = S(widget.zh);
    final type = data['type'].toString();
    return AlertDialog(
      title: Text(
        widget.isGroup ? s.t('Proxy Group', '代理组') : s.t('Proxy', '代理'),
      ),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              TextFormField(
                initialValue: (data['name'] ?? '').toString(),
                decoration: InputDecoration(
                  labelText: s.t('Name', '名称'),
                  isDense: true,
                ),
                onChanged: (v) => data['name'] = v,
              ),
              const SizedBox(height: 10),
              CmSegmentedSelect<String>(
                value: type,
                items: widget.isGroup
                    ? const ['select', 'url-test', 'fallback', 'load-balance']
                    : const ['ss', 'vmess', 'socks5', 'http'],
                label: (v) => v,
                onChanged: (v) => setState(() => data['type'] = v),
              ),
              if (widget.isGroup && type != 'select') ...[
                const SizedBox(height: 10),
                TextFormField(
                  initialValue:
                      (data['url'] ?? 'http://www.gstatic.com/generate_204')
                          .toString(),
                  decoration: const InputDecoration(
                    labelText: 'URL',
                    isDense: true,
                  ),
                  onChanged: (v) => data['url'] = v,
                ),
                const SizedBox(height: 8),
                TextFormField(
                  initialValue: (data['interval'] ?? 600).toString(),
                  decoration: InputDecoration(
                    labelText: s.t('Interval (s)', '间隔（秒）'),
                    isDense: true,
                  ),
                  onChanged: (v) => data['interval'] = v,
                ),
              ],
              if (!widget.isGroup) ...[
                const SizedBox(height: 10),
                TextFormField(
                  initialValue: (data['server'] ?? '').toString(),
                  decoration: InputDecoration(
                    labelText: s.t('Server', '服务器'),
                    isDense: true,
                  ),
                  onChanged: (v) => data['server'] = v,
                ),
                const SizedBox(height: 8),
                TextFormField(
                  initialValue: (data['port'] ?? '').toString(),
                  decoration: InputDecoration(
                    labelText: s.t('Port', '端口'),
                    isDense: true,
                  ),
                  onChanged: (v) => data['port'] = v,
                ),
              ],
              if (error.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(
                    error,
                    style: TextStyle(color: CmTokens.of(context).error),
                  ),
                ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(s.t('Cancel', '取消')),
        ),
        CmActionButton(
          label: s.t('Save', '保存'),
          primary: true,
          onPressed: _submit,
        ),
      ],
    );
  }
}
