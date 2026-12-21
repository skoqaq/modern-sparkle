part of 'main.dart';

extension _ProfileTools on _ClientState {
  Widget sideMenu(
    BuildContext context,
    Color rail,
    Color background,
    bool dark,
  ) {
    final saved = (settings['menuOrder'] as String? ?? '')
        .split(',')
        .map((n) => (n == 'CoreCfg' || n == 'Feedback') ? 'Core' : n);
    final order = <int>{
      for (final name in saved)
        if (pages.contains(name)) pages.indexOf(name),
      ...List.generate(pages.length, (i) => i),
    }.toList();
    final selected = order.indexOf(page);
    Future<void> reorderMenu(Offset position) async {
      final box =
          nav.currentState!.overlay!.context.findRenderObject() as RenderBox;
      final yes = await showMenu<bool>(
        context: context,
        position: RelativeRect.fromRect(
          box.globalToLocal(position) & Size.zero,
          Offset.zero & box.size,
        ),
        items: [
          PopupMenuItem(
            value: true,
            height: 32,
            child: Text(tr('Reorder', '调整顺序')),
          ),
        ],
      );
      if (yes == true) repaint(() => sortingMenu = true);
    }

    return ColoredBox(
      color: background,
      child: Column(
        children: [
          for (final (index, i) in order.indexed)
            Expanded(
              child: Builder(
                builder: (ctx) {
                  final content = Semantics(
                    selected: page == i,
                    button: true,
                    child: Material(
                      color: page == i ? background : rail,
                      borderRadius: BorderRadius.only(
                        topRight: Radius.circular(
                          index == selected + 1 ? 10 : 0,
                        ),
                        bottomRight: Radius.circular(
                          index == selected - 1 ? 10 : 0,
                        ),
                      ),
                      child: InkWell(
                        onSecondaryTapDown: (e) =>
                            reorderMenu(e.globalPosition),
                        onTap: () {
                          if (sortingMenu || page == i) return;
                          repaint(() {
                            page = i;
                            if (i == 3) previousLogBatch = null;
                            paused = false;
                          });
                          if (i == 2) loadProfileTimes();
                          poll();
                        },
                        child: Center(
                          child: Text(
                            zh ? cn[i] : pages[i],
                            style: TextStyle(
                              fontSize: 16,
                              letterSpacing: 0,
                              color: page == i
                                  ? (dark ? Colors.white : Colors.black)
                                  : const Color(0xff747d88),
                            ),
                          ),
                        ),
                      ),
                    ),
                  );
                  if (!sortingMenu) return content;
                  return DragTarget<int>(
                    onAcceptWithDetails: (v) {
                      order.remove(v.data);
                      order.insert(index, v.data);
                      setting(
                        'menuOrder',
                        order.map((n) => pages[n]).join(','),
                      );
                    },
                    builder: (ctx, _, _) => Draggable<int>(
                      data: i,
                      feedback: Material(
                        child: Padding(
                          padding: const EdgeInsets.all(10),
                          child: Text(zh ? cn[i] : pages[i]),
                        ),
                      ),
                      child: content,
                    ),
                  );
                },
              ),
            ),
        ],
      ),
    );
  }

  Future<void> showProfileMenu(Json profile, Offset position) async {
    try {
      final id = profile['time'];
      final info = await api.call('profile-info', {'id': id}) as Json;
      final remote = (info['url'] as String? ?? '').isNotEmpty;
      if (!mounted) return;
      final action = await cfwMenu(
        nav.currentContext!,
        position,
        subscriptionMenu(
          remote: remote,
          home: (info['homeWeb'] as String? ?? '').isNotEmpty,
          chinese: zh,
        ),
        chinese: zh,
      );
      if (action == null) return;
      switch (action) {
        case 'edit':
          await edit(profile);
        case 'home':
        case 'external':
        case 'reveal':
          await api.call('profile-$action', {'id': id});
        case 'refresh':
          await operate(() => api.call('refresh', {'id': id}));
        case 'action':
          await operate(() async {
            final r = await api.call('run-action', {
              'key': 'profile',
              'id': id,
            });
            if (r != null) notify(r.toString());
          });
        case 'delete':
          if (await confirm(
            tr('Are you sure to delete "', '确定删除“') +
                profile['name'] +
                tr('"?', '”吗？'),
          )) {
            await operate(() => api.call('delete', {'id': id}));
          }
        case 'copy':
          final name = await prompt(tr('Copy profile', '复制配置'), '');
          if (name != null) {
            await operate(
              () => api.call('profile-copy', {'id': id, 'name': name}),
            );
          }
        case 'settings':
          final labels = <String, String>{
            'name': tr('Name', '名称'),
            'url': 'URL',
            'headers': tr('Headers', '请求头'),
            'interval': tr('Update Interval (hour)', '更新间隔（小时）'),
            'cron': tr('Update Cron (UNIX)', '定时更新（UNIX Cron）'),
          };
          final form = await generalFields(
            tr('Edit profile information', '编辑配置信息'),
            {for (final e in labels.entries) e.value: info[e.key] ?? ''},
            multiline: {labels['headers']!},
          );
          if (form != null) {
            await operate(
              () => api.call('profile-settings', {
                'id': id,
                'value': {for (final e in labels.entries) e.key: form[e.value]},
              }),
            );
          }
        case 'qr':
          await showProfileQR(profile);
        case 'diff':
          await showProfileDiff(id);
        case 'parsers':
          final matches = List<String>.from(
            await api.call('profile-parsers', {'id': id}),
          );
          final title = zh
              ? '找到 ${matches.length} 个匹配的预处理器'
              : 'Found ${matches.length} matching parsers';
          final which = await generalChoice(
            title,
            [tr('Edit Parsers', '编辑预处理器'), tr('OK', '确定')],
            detail: matches
                .asMap()
                .entries
                .map((e) => '${e.key + 1}. ${e.value}')
                .join('\n'),
          );
          if (which == 0) {
            final item = sections
                .expand((g) => List<Json>.from(g['items']))
                .where((e) => e['key'] == 'profileParsersText')
                .firstOrNull;
            if (item != null) {
              final text = await editDocument(
                caption(item),
                settings['profileParsersText'] as String? ??
                    'parsers: # array\n',
                'yaml',
                internal: true,
              );
              if (text != null) setting('profileParsersText', text);
            }
          }
        case 'proxies':
        case 'rules':
          await editProfileSections(id, action);
      }
    } catch (e) {
      if (mounted) notify(e.toString());
    }
  }

  Future<void> editProfileSections(String id, String action) async {
    final model = await api.call('profile-model', {'id': id}) as Json;
    if (mounted) {
      repaint(() {
        editingProfile = id;
        editingRules = action == 'rules';
        editorModel = model;
      });
    }
  }

  Future<void> showProfileDiff(String id) async {
    var diff = await api.call('profile-diff', {'id': id}) as Json;
    final exists = diff['exists'] == true;
    final choice = await generalChoice(
      'Diff',
      exists
          ? [tr('Make changes', '修改'), tr('Delete diff files', '删除差异文件')]
          : [tr('Init diff files', '初始化差异文件')],
    );
    if (choice == null) return;
    if (choice == 1) {
      if (await confirm(
        tr('Are you sure to delete diff files?', '确定删除差异文件？'),
      )) {
        await api.call('profile-diff', {'id': id, 'key': 'delete'});
      }
      return;
    }
    if (!exists) {
      diff = await api.call('profile-diff', {'id': id, 'key': 'init'}) as Json;
    }
    var change = diff['change'] as String;
    if (!mounted) return;
    final save = await showDialog<bool>(
      context: nav.currentContext!,
      builder: (ctx) => AlertDialog(
        title: const Text('Diff'),
        content: SizedBox(
          width: 740,
          height: 340,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: SingleChildScrollView(
                  child: SelectableText(
                    diff['base'],
                    style: TextStyle(
                      fontFamily: 'monospace',
                      fontSize: (settings['editorFontSize'] as num? ?? 13)
                          .toDouble(),
                    ),
                  ),
                ),
              ),
              const VerticalDivider(),
              Expanded(
                child: TextFormField(
                  initialValue: change,
                  expands: true,
                  minLines: null,
                  maxLines: null,
                  textAlignVertical: TextAlignVertical.top,
                  style: TextStyle(
                    fontFamily: 'monospace',
                    fontSize: (settings['editorFontSize'] as num? ?? 13)
                        .toDouble(),
                  ),
                  onChanged: (v) => change = v,
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(tr('Cancel', '取消')),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(tr('Save', '保存')),
          ),
        ],
      ),
    );
    if (save == true) {
      await api.call('profile-diff', {'id': id, 'key': 'save', 'text': change});
    }
  }

  Future<void> showProfileQR(Json p) async {
    var scheme = true;
    Future<String> load() => api
        .call('profile-qr', {'id': p['time'], 'key': scheme ? 'scheme' : ''})
        .then((v) => v as String);
    var encoded = load();
    await showDialog<void>(
      context: nav.currentContext!,
      builder: (_) => StatefulBuilder(
        builder: (ctx, refresh) => Dialog(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                FutureBuilder<String>(
                  future: encoded,
                  builder: (_, v) => v.hasError
                      ? Text(v.error.toString())
                      : v.hasData
                      ? Image.memory(
                          base64Decode(v.data!),
                          width: 230,
                          height: 230,
                          semanticLabel: tr('Subscription QR code', '订阅二维码'),
                          filterQuality: FilterQuality.none,
                        )
                      : const SizedBox(width: 230, height: 230),
                ),
                SelectableText(
                  scheme
                      ? 'clash://install-config?url=${Uri.encodeComponent(p['url'])}'
                      : p['url'],
                ),
                TextButton(
                  onPressed: () => refresh(() {
                    scheme = !scheme;
                    encoded = load();
                  }),
                  child: Text(
                    scheme
                        ? tr('Remove Scheme', '移除协议前缀')
                        : tr('Include Scheme', '包含协议前缀'),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
