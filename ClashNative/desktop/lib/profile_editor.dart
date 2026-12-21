part of 'main.dart';

typedef _DraggedProxy = ({
  String name,
  List<dynamic> source,
  int index,
  bool member,
});

List<String> _ruleParts(String raw) {
  final parts = <String>[];
  var depth = 0, start = 0;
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

class CfwProfileEditor extends StatefulWidget {
  const CfwProfileEditor({
    super.key,
    required this.model,
    required this.rulesView,
    required this.chinese,
    required this.save,
    required this.cancel,
    required this.refreshProvider,
  });
  final Json model;
  final bool rulesView, chinese;
  final Future<void> Function(Json) save;
  final Future<void> Function(String) refreshProvider;
  final VoidCallback cancel;
  @override
  State<CfwProfileEditor> createState() => _CfwProfileEditorState();
}

class _CfwProfileEditorState extends State<CfwProfileEditor> {
  List<dynamic> get nodes => widget.model['proxies'];
  List<dynamic> get groups => widget.model['proxy-groups'];
  List<dynamic> get rules => widget.model['rules'];
  String search = '', error = '';
  bool saving = false;
  String t(String en, String zh) => widget.chinese ? zh : en;
  Future<void> save() async {
    if (saving) return;
    setState(() {
      saving = true;
      error = '';
    });
    try {
      await widget.save({
        for (final k in ['proxies', 'proxy-groups', 'rules'])
          k: widget.model[k],
      });
    } catch (e) {
      if (mounted) setState(() => error = e.toString());
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  Widget command(
    String text,
    Color color,
    VoidCallback? tap, {
    bool small = false,
  }) => ElevatedButton(
    style: ElevatedButton.styleFrom(
      backgroundColor: color,
      foregroundColor: Colors.white,
      minimumSize: Size(small ? 46 : 80, small ? 24 : 34),
      padding: EdgeInsets.symmetric(horizontal: small ? 8 : 12),
      visualDensity: VisualDensity.standard,
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(5)),
    ),
    onPressed: tap,
    child: Text(text, style: TextStyle(fontSize: small ? 13 : 16)),
  );
  Widget iconAction(IconData icon, String hint, VoidCallback tap) => IconButton(
    tooltip: hint,
    onPressed: tap,
    padding: EdgeInsets.zero,
    constraints: const BoxConstraints.tightFor(width: 28, height: 28),
    icon: Icon(icon, size: 16, color: Colors.white),
  );
  @override
  Widget build(BuildContext context) {
    final isRules = widget.rulesView;
    return Column(
      children: [
        Material(
          color: Theme.of(context).scaffoldBackgroundColor,
          elevation: isRules ? 0 : 2,
          child: Container(
            height: 60,
            padding: const EdgeInsets.symmetric(horizontal: 38),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    isRules
                        ? (widget.chinese
                              ? '前 100 条匹配规则（${rules.length}）'
                              : 'Top 100 matching rules(${rules.length}).')
                        : t(
                            'Drag to sort or add to the list on the right.',
                            '拖动即可排序或拖入右侧列表。',
                          ),
                    style: const TextStyle(fontSize: 17),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                if (isRules) ...[
                  command(t('Add', '添加'), const Color(0xff30a8dd), addRule),
                  const SizedBox(width: 12),
                ],
                command(
                  t('Save', '保存'),
                  isRules ? const Color(0xff41b883) : const Color(0xff30a8dd),
                  saving ? null : save,
                ),
                const SizedBox(width: 12),
                command(
                  t('Cancel', '取消'),
                  const Color(0xffbac800),
                  widget.cancel,
                ),
              ],
            ),
          ),
        ),
        if (error.isNotEmpty)
          SelectableText(
            error,
            style: TextStyle(color: Theme.of(context).colorScheme.error),
          ),
        Expanded(child: isRules ? ruleList() : proxyLists()),
      ],
    );
  }

  Future<void> addRule() async {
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
      for (final g in [...groups, ...nodes]) g['name'] as String,
    }.toList();
    var type = '', policy = '', content = '';
    final rule = await showDialog<String>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, repaint) => AlertDialog(
          title: Text(t('Add rule', '添加规则')),
          content: SizedBox(
            width: 450,
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (type != 'MATCH')
                    TextField(
                      autofocus: true,
                      decoration: InputDecoration(hintText: t('Content', '内容')),
                      onChanged: (v) => repaint(() => content = v),
                    ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 5,
                    children: [
                      for (final v in types)
                        ChoiceChip(
                          label: Text(v),
                          selected: v == type,
                          onSelected: (_) => repaint(() => type = v),
                        ),
                    ],
                  ),
                  const Divider(),
                  Wrap(
                    spacing: 5,
                    children: [
                      for (final v in policies)
                        ChoiceChip(
                          label: Text(v),
                          selected: v == policy,
                          onSelected: (_) => repaint(() => policy = v),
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
              child: Text(t('Cancel', '取消')),
            ),
            TextButton(
              onPressed:
                  type.isEmpty ||
                      policy.isEmpty ||
                      (type != 'MATCH' && content.trim().isEmpty)
                  ? null
                  : () => Navigator.pop(
                      ctx,
                      [
                        type,
                        if (type != 'MATCH') content.trim(),
                        policy,
                      ].join(','),
                    ),
              child: Text(t('Add', '添加')),
            ),
          ],
        ),
      ),
    );
    if (rule != null && mounted) setState(() => rules.insert(0, rule));
  }

  Widget ruleList() {
    final indices = [
      for (final (i, r) in rules.indexed)
        if (r.toString().toLowerCase().contains(search.toLowerCase())) i,
    ].take(100).toList();
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(40, 0, 40, 8),
          child: SizedBox(
            height: 40,
            child: TextField(
              decoration: InputDecoration(
                isDense: true,
                border: const OutlineInputBorder(),
                hintText: t('filter by keywords', '输入关键词筛选'),
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 10,
                ),
              ),
              onChanged: (v) => setState(() => search = v),
            ),
          ),
        ),
        Expanded(
          child: ListView.builder(
            itemCount: indices.length,
            itemBuilder: (context, idx) {
              final index = indices[idx],
                  raw = rules[index].toString(),
                  parts = _ruleParts(raw);
              final type = parts.first, target = type == 'MATCH' ? 1 : 2;
              final payload = target == 2 && parts.length > 1 ? parts[1] : '',
                  policy = parts.length > target ? parts[target] : '';
              return Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 22,
                  vertical: 5,
                ),
                decoration: BoxDecoration(
                  border: Border(
                    bottom: BorderSide(color: Theme.of(context).dividerColor),
                  ),
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: InkWell(
                        onTap: type == 'RULE-SET'
                            ? () async {
                                try {
                                  await widget.refreshProvider(payload);
                                } catch (e) {
                                  if (mounted) {
                                    setState(() => error = e.toString());
                                  }
                                }
                              }
                            : null,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              payload.isEmpty ? type : payload,
                              style: const TextStyle(fontSize: 16),
                            ),
                            Text(
                              type,
                              style: const TextStyle(
                                fontSize: 12,
                                color: Colors.grey,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    DecoratedBox(
                      decoration: BoxDecoration(
                        color: const Color(0xff746c87),
                        borderRadius: BorderRadius.circular(3),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 3,
                        ),
                        child: Text(
                          policy,
                          style: const TextStyle(color: Colors.white),
                        ),
                      ),
                    ),
                    for (final (glyph, label, move) in [
                      (Icons.north, t('Move to top', '移至顶部'), 0),
                      (Icons.south, t('Move to bottom', '移至底部'), 1),
                      (Icons.delete, t('Delete', '删除'), 2),
                    ])
                      IconButton(
                        tooltip: label,
                        constraints: const BoxConstraints.tightFor(
                          width: 27,
                          height: 30,
                        ),
                        padding: EdgeInsets.zero,
                        icon: Icon(glyph, size: 17),
                        onPressed: () => setState(() {
                          final item = rules.removeAt(index);
                          if (move == 0) rules.insert(0, item);
                          if (move == 1) rules.add(item);
                        }),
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

  void rename(String old, String value) {
    for (final g in groups) {
      final list = g['proxies'];
      if (list is List) {
        for (var i = 0; i < list.length; i++) {
          if (list[i] == old) list[i] = value;
        }
      }
    }
    for (var i = 0; i < rules.length; i++) {
      final parts = _ruleParts(rules[i].toString()),
          idx = parts.first == 'MATCH' ? 1 : 2;
      if (parts.length > idx && parts[idx] == old) {
        parts[idx] = value;
        rules[i] = parts.join(',');
      }
    }
  }

  Future<void> editItem(bool group, [Json? old]) async {
    final updated = await showDialog<Json>(
      context: context,
      builder: (c) => _ProxyForm(
        group: group,
        old: old,
        chinese: widget.chinese,
        names: {
          'DIRECT',
          'REJECT',
          for (final n in [...nodes, ...groups])
            if (!identical(n, old)) n['name'] as String,
        },
      ),
    );
    if (updated == null || !mounted) return;
    final list = group ? groups : nodes;
    setState(() {
      if (old == null) {
        list.add(updated);
        return;
      }
      final i = list.indexOf(old);
      if (i < 0) return;
      if (old['name'] != updated['name']) rename(old['name'], updated['name']);
      list[i] = updated;
    });
  }

  void drop(
    _DraggedProxy item,
    List<dynamic> target,
    int position,
    bool members,
  ) {
    if (!members && !identical(item.source, target)) return;
    if (members && (item.member || !identical(item.source, target))) {
      if (!identical(item.source, target) && target.contains(item.name)) return;
    }
    setState(() {
      dynamic value = item.name;
      if (identical(item.source, target) || item.member) {
        value = item.source.removeAt(item.index);
        if (identical(item.source, target) && item.index < position) position--;
      }
      target.insert(position.clamp(0, target.length), value);
    });
  }

  Widget dropZone(
    List<dynamic> target,
    int index,
    bool members,
    Widget child, {
    String? group,
  }) => DragTarget<_DraggedProxy>(
    onWillAcceptWithDetails: (d) =>
        (members || identical(d.data.source, target)) && d.data.name != group,
    onAcceptWithDetails: (d) => drop(d.data, target, index, members),
    builder: (ctx, candidates, _) => DecoratedBox(
      decoration: BoxDecoration(
        border: Border(
          top: BorderSide(
            width: 2,
            color: candidates.isEmpty
                ? Colors.transparent
                : const Color(0xff41b883),
          ),
        ),
      ),
      child: child,
    ),
  );
  Widget line(
    String name, {
    required bool purple,
    VoidCallback? edit,
    VoidCallback? remove,
  }) => Material(
    color: purple ? const Color(0xff837391) : const Color(0xff60616d),
    elevation: 2,
    borderRadius: BorderRadius.circular(5),
    child: InkWell(
      onTap: edit,
      child: Padding(
        padding: const EdgeInsets.only(left: 10, right: 5),
        child: SizedBox(
          height: 34,
          child: Row(
            children: [
              Expanded(
                child: Text(
                  name,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 16, color: Colors.white),
                ),
              ),
              if (remove != null)
                iconAction(Icons.delete, t('Delete', '删除'), remove),
            ],
          ),
        ),
      ),
    ),
  );
  Widget drag(_DraggedProxy item, Widget child) => Draggable<_DraggedProxy>(
    data: item,
    feedback: SizedBox(width: 168, child: line(item.name, purple: item.member)),
    child: child,
  );
  Widget heading(String title, {VoidCallback? add, String? type}) => SizedBox(
    height: 36,
    child: Row(
      children: [
        Expanded(child: Text(title, style: const TextStyle(fontSize: 13))),
        if (type != null)
          Text('( $type )', style: const TextStyle(fontSize: 13)),
        if (add != null)
          command(t('Add', '添加'), const Color(0xff657993), add, small: true),
      ],
    ),
  );
  Widget sourceList(List<dynamic> items, bool group) => Column(
    children: [
      heading(
        group ? t('Proxy Groups', '代理组') : t('Proxies', '代理'),
        add: () => editItem(group),
      ),
      for (final (i, v) in items.indexed)
        dropZone(
          items,
          i,
          false,
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: drag(
              (
                name: v['name'] as String,
                source: items,
                index: i,
                member: false,
              ),
              line(
                v['name'],
                purple: false,
                edit: () => editItem(group, v),
                remove: () => setState(() {
                  items.removeAt(i);
                  for (final g in groups) {
                    (g['proxies'] as List?)?.removeWhere((n) => n == v['name']);
                  }
                }),
              ),
            ),
          ),
        ),
      dropZone(
        items,
        items.length,
        false,
        const SizedBox(height: 5, width: double.infinity),
      ),
    ],
  );
  Widget proxyLists() => Row(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Expanded(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(20, 12, 15, 20),
          children: [
            heading(t('Special Proxies', '特殊代理')),
            for (final name in ['DIRECT', 'REJECT'])
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: drag((
                  name: name,
                  source: const [],
                  index: 0,
                  member: false,
                ), line(name, purple: false)),
              ),
            sourceList(groups, true),
            sourceList(nodes, false),
          ],
        ),
      ),
      Expanded(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(15, 12, 20, 20),
          children: [
            for (final g in groups) ...[
              heading(g['name'], type: g['type']),
              groupMembers(g),
            ],
          ],
        ),
      ),
    ],
  );
  Widget groupMembers(Json group) {
    final List<dynamic> members = group['proxies'] as List? ?? [];
    void accept(_DraggedProxy v, int idx) {
      group['proxies'] = members;
      drop(v, members, idx, true);
    }

    Widget target(int idx, Widget child) => DragTarget<_DraggedProxy>(
      onWillAcceptWithDetails: (d) => d.data.name != group['name'],
      onAcceptWithDetails: (d) => accept(d.data, idx),
      builder: (c, values, _) => Container(
        decoration: BoxDecoration(
          border: Border(
            top: BorderSide(
              width: 2,
              color: values.isEmpty
                  ? Colors.transparent
                  : const Color(0xff41b883),
            ),
          ),
        ),
        child: child,
      ),
    );
    return Column(
      children: [
        for (final (i, n) in members.indexed)
          target(
            i,
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: drag(
                (name: n.toString(), source: members, index: i, member: true),
                line(
                  n.toString(),
                  purple: true,
                  remove: () => setState(() => members.removeAt(i)),
                ),
              ),
            ),
          ),
        target(
          members.length,
          const SizedBox(height: 18, width: double.infinity),
        ),
      ],
    );
  }
}
