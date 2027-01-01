// ignore_for_file: deprecated_member_use

part of 'main.dart';

extension _PreferenceViews on _ClientState {
  Widget pageHeader({required Widget child, double padding = 20}) => Builder(
    builder: (context) => Container(
      height: 80,
      width: double.infinity,
      padding: EdgeInsets.symmetric(horizontal: padding),
      decoration: BoxDecoration(
        border: Border(
          bottom: BorderSide(color: Theme.of(context).dividerColor),
        ),
      ),
      alignment: Alignment.center,
      child: child,
    ),
  );

  bool platformMatches(Object? platform) {
    if (platform == null || platform == '') return true;
    if (platform == 'desktop') return Platform.isWindows || Platform.isLinux;
    return platform == Platform.operatingSystem;
  }

  List<Json> get availableSections =>
      sections.where((g) => platformMatches(g['platform'])).toList();
  String caption(Json item) => (zh ? item['zh'] : item['en']) as String;
  bool condition(String expression) {
    final parts = expression.split('=');
    return settings[parts.first].toString() == parts.last;
  }

  bool visibleItem(Json item) =>
      platformMatches(item['platform']) &&
      (item['when'] == null || condition(item['when'])) &&
      (item['unless'] == null || !condition(item['unless']));

  Widget toggleControl(bool value, VoidCallback? onTap, {String? label}) =>
      Semantics(
        label: label,
        enabled: onTap != null,
        toggled: value,
        button: true,
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            onTap: onTap,
            borderRadius: BorderRadius.circular(12),
            child: SizedBox(
              width: 40,
              height: 30,
              child: Align(
                alignment: Alignment.centerRight,
                child: Container(
                  width: 36,
                  height: 20,
                  padding: const EdgeInsets.symmetric(horizontal: 3),
                  decoration: BoxDecoration(
                    color: const Color(0xffbfbaba),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  alignment: value ? Alignment.centerRight : Alignment.centerLeft,
                  child: Container(
                    width: 14,
                    height: 14,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: value
                          ? const Color(0xff13af42)
                          : const Color(0xffd44545),
                    ),
                    alignment: Alignment.center,
                    child: Icon(
                      value ? Icons.check : Icons.close,
                      size: 10,
                      color: Colors.white,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );

  Widget settingsPage() => LayoutBuilder(
    builder: (ctx, box) {
      final dark = Theme.of(ctx).brightness == Brightness.dark;
      final panel =
          settings['systemTheme'] != true && settings['theme'] == 'festival'
          ? const Color(0xffeda94c)
          : dark
          ? const Color(0xff606068)
          : const Color(0xfff1f1f1);
      final sections = availableSections;
      Widget command(String name, VoidCallback tap) => TextButton(
        style: TextButton.styleFrom(
          backgroundColor: panel,
          foregroundColor: dark
              ? const Color(0xffff5f5f)
              : const Color(0xffd61212),
          padding: EdgeInsets.symmetric(
            horizontal: box.maxWidth < 560 ? 8 : 15,
            vertical: 5,
          ),
          textStyle: const TextStyle(
            fontSize: 14,
            fontWeight: FontWeight.w400,
            letterSpacing: 0,
          ),
          visualDensity: VisualDensity.standard,
          minimumSize: const Size(0, 28),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(3)),
        ),
        onPressed: busy ? null : tap,
        child: Text(name),
      );
      return Column(
        children: [
          pageHeader(
            child: Row(
              children: [
                Text(
                  tr('Settings', '设置'),
                  style: const TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.w400,
                    letterSpacing: 0,
                  ),
                ),
                const Spacer(),
                command(tr('Reset All Settings', '重置所有设置'), resetPreferences),
                const SizedBox(width: 10),
                command(tr('Force Quit', '强制退出'), () async {
                  if (await confirm(
                    tr('Stop the core and quit?', '停止内核并退出？'),
                  )) {
                    await exitClient();
                  }
                }),
                const SizedBox(width: 10),
                command(tr('Quit', '退出'), () => closeNormally()),
              ],
            ),
          ),
          Expanded(
            child: Stack(
              fit: StackFit.expand,
              children: [
                Scrollbar(
                  controller: settingsScroll,
                  child: SingleChildScrollView(
                    key: const PageStorageKey('settings'),
                    controller: settingsScroll,
                    padding: EdgeInsets.fromLTRB(
                      10 + box.maxWidth * .02,
                      10,
                      26 + (box.maxWidth - 16) * .02,
                      20,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        for (final group in sections)
                          Padding(
                            key: sectionAnchors.putIfAbsent(
                              group['en'],
                              GlobalKey.new,
                            ),
                            padding: const EdgeInsets.only(bottom: 10),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                SizedBox(
                                  height: 34,
                                  child: Align(
                                    alignment: Alignment.centerLeft,
                                    child: Text(
                                      caption(group),
                                      style: const TextStyle(
                                        fontSize: 16,
                                        fontWeight: FontWeight.w400,
                                        letterSpacing: 0,
                                      ),
                                    ),
                                  ),
                                ),
                                Material(
                                  color: panel,
                                  borderRadius: BorderRadius.circular(3),
                                  clipBehavior: Clip.antiAlias,
                                  child: Padding(
                                    padding: const EdgeInsets.all(5),
                                    child: Column(
                                      children: [
                                        for (final item in List<Json>.from(
                                          group['items'],
                                        ).where(visibleItem))
                                          preferenceRow(item),
                                      ],
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
                CfwSectionNavigator(
                  labels: sections.map(caption).toList(),
                  onSelected: (i) {
                    final target =
                        sectionAnchors[sections[i]['en']]?.currentContext;
                    if (target != null) {
                      Scrollable.ensureVisible(
                        target,
                        duration: const Duration(milliseconds: 160),
                      );
                    }
                  },
                ),
              ],
            ),
          ),
        ],
      );
    },
  );

  String displayChoice(String v) {
    const chinese = {
      'default': '默认',
      'submenu': '子菜单',
      'hidden': '隐藏',
      'Custom': '自定义',
      'festival': '节日',
      'cyberpunk': '赛博朋克',
      'latency': '按延迟',
      'alphabet': '按名称',
      'mean': '平均延迟',
      'none': '保留连接',
      'chain': '仅相关连接',
      'all': '全部断开',
      'proxy': '仅代理名称',
      'group': '仅代理组名称',
      'both': '完整代理链',
    };
    const english = {
      'default': 'Default',
      'submenu': 'Submenu',
      'hidden': 'Hidden',
      'festival': 'Festival',
      'cyberpunk': 'Cyberpunk',
      'latency': 'Latency',
      'alphabet': 'Alphabet',
      'mean': 'Mean Delay',
      'none': 'None',
      'chain': 'Chain',
      'all': 'All',
      'proxy': 'Proxy',
      'group': 'Group',
      'both': 'Both',
      'light': 'Light',
      'dark': 'Dark',
    };
    return zh ? chinese[v] ?? optionLabel(v) : english[v] ?? optionLabel(v);
  }

  Widget preferenceRow(Json item) {
    final key = item['key'] as String,
        label = caption(item),
        type = item['type'] as String;
    final value = settings[key] ?? item['default'];
    Future<void> activate() => editPreference(item, value);
    Widget control;
    if (type == 'switch') {
      control = toggleControl(value == true, busy ? null : () => activate());
    } else if (type == 'choice') {
      control = CfwSelect<String>(
        value: value.toString(),
        items: List<String>.from(item['options']),
        label: displayChoice,
        onChanged: busy ? null : (v) => setting(key, v),
      );
    } else if (type == 'number' || type == 'text' || type == 'file') {
      final field = _PreferenceInput(
        key: ValueKey(key),
        value: value.toString(),
        label: label,
        suffix: item['unit'] == 'lines' ? tr('lines', '行') : item['unit'] ?? '',
        onSaved: (text) {
          if (type == 'number') {
            final n = int.tryParse(text.trim());
            if (n == null || n < item['min'] || n > item['max']) {
              notify('${item['min']}–${item['max']}');
              return false;
            }
            setting(key, n);
          } else {
            setting(key, text);
          }
          return true;
        },
      );
      control = ConstrainedBox(
        constraints: BoxConstraints(maxWidth: type == 'number' ? 125 : 250),
        child: Row(
          children: [
            Expanded(child: field),
            if (type == 'file')
              InkWell(
                onTap: busy ? null : activate,
                child: preferenceLink(tr('Browse', '浏览')),
              ),
          ],
        ),
      );
    } else {
      final text = switch (type) {
        'action' => switch (key) {
          'renew-secret' => tr('Update', '更新'),
          'clear-fakeip' || 'clear-dns' => tr('Clear', '清空'),
          'tray-run' => tr('Run', '运行'),
          'parser-log' || 'actions-log' => tr('View', '查看'),
          'import-folder' || 'link-folder' => tr('Choose folder', '选择目录'),
          _ => tr('Open', '打开'),
        },
        'document' || 'order' => tr('Edit', '编辑'),
        'number' =>
          '$value ${item['unit'] == 'lines' ? tr('lines', '行') : item['unit'] ?? ''}',
        'interface' => value == '' ? tr('Select', '选择') : value.toString(),
        'shortcut' => shortcutLabel(value),
        _ => value == '' ? tr('Edit', '编辑') : value.toString(),
      };
      control = InkWell(
        onTap: busy ? null : activate,
        child: preferenceLink(text),
      );
    }
    final hint = item[zh ? 'helpZh' : 'help'] as String?;
    return SizedBox(
      height: 35,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10),
        child: Row(
          children: [
            Expanded(
              flex: 5,
              child: Row(
                children: [
                  Flexible(
                    child: Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w400,
                        letterSpacing: 0,
                      ),
                    ),
                  ),
                  if (hint != null)
                    Padding(
                      padding: const EdgeInsets.only(left: 4),
                      child: Tooltip(
                        message: hint,
                        child: const Icon(
                          Icons.info,
                          size: 13,
                          color: Color(0xff77818a),
                        ),
                      ),
                    ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Flexible(
              flex: 5,
              child: Align(alignment: Alignment.centerRight, child: control),
            ),
          ],
        ),
      ),
    );
  }

  Widget preferenceLink(String text) => Padding(
    padding: const EdgeInsets.only(left: 2, top: 4, bottom: 4),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Flexible(
          child: Text(
            text,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w400,
              letterSpacing: 0,
            ),
          ),
        ),
        const Icon(Icons.arrow_right, size: 16, color: Color(0xff78828c)),
      ],
    ),
  );

  Future<void> resetPreferences() async {
    if (await confirm(
      tr(
        'Restore default settings? Your profiles will be kept.',
        '恢复默认设置？已保存的配置会保留。',
      ),
    )) {
      await operate(() async {
        await api.call('reset-preferences');
        await sync();
        await configureShortcuts();
        await setupTray();
      });
    }
  }

  Future<void> editPreference(Json item, dynamic value) async {
    final key = item['key'] as String, title = caption(item);
    switch (item['type']) {
      case 'switch':
        setting(key, value != true);
      case 'action':
        switch (key) {
          case 'import-folder':
          case 'link-folder':
            final path = await getDirectoryPath();
            if (path != null &&
                await confirm(
                  key == 'link-folder'
                      ? tr(
                          'Use the selected catalog in place? Edits will be written to it. Choose ~/.config/clash to share one catalog with CFW 0.20.21 and ClashModern.',
                          '直接使用所选订阅目录并将编辑写入其中？选择 ~/.config/clash 可与 CFW 0.20.21、ClashModern 共用同一份订阅。',
                        )
                      : tr(
                          'Import this catalog and back up the current list?',
                          '导入这份订阅清单并备份当前清单？',
                        ),
                )) {
              await operate(() => api.call(key, {'path': path}));
            }
          case 'folder-path':
            final linked = state['profilesLinked'] == true;
            final legacy = (state['legacyProfiles'] ?? '').toString();
            final choice = await showDialog<String>(
              context: nav.currentContext!,
              builder: (c) => SimpleDialog(
                title: Text(title),
                children: [
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 24,
                      vertical: 2,
                    ),
                    child: Text(
                      linked
                          ? tr(
                              'Shared with CFW 0.20.21 and ClashModern',
                              '已与 CFW 0.20.21、ClashModern 共用',
                            )
                          : tr('Independent copy', '独立副本'),
                      style: const TextStyle(fontSize: 12),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 24,
                      vertical: 4,
                    ),
                    child: SelectableText(state['profiles'] ?? ''),
                  ),
                  if (!linked && legacy.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 24,
                        vertical: 2,
                      ),
                      child: Text(
                        tr('Shared catalog: $legacy', '共享目录：$legacy'),
                        style: const TextStyle(fontSize: 12),
                      ),
                    ),
                  if (!linked && legacy.isNotEmpty)
                    SimpleDialogOption(
                      onPressed: () => Navigator.pop(c, 'default'),
                      child: Text(
                        tr('Merge & link shared directory', '合并并关联共享目录'),
                      ),
                    ),
                  SimpleDialogOption(
                    onPressed: () => Navigator.pop(c, 'open'),
                    child: Text(tr('Open Folder', '打开目录')),
                  ),
                  SimpleDialogOption(
                    onPressed: () => Navigator.pop(c, 'select'),
                    child: Text(tr('Select folder', '选择目录')),
                  ),
                ],
              ),
            );
            if (choice == 'default') {
              await operate(() => api.call('link-default-profiles'));
            }
            if (choice == 'open') {
              await operate(() => api.call('open-folder', {'key': 'profiles'}));
            }
            if (choice == 'select') {
              final directory = await getDirectoryPath();
              if (directory != null &&
                  await confirm(
                    tr(
                      'Use this subscription catalog in place? Edits will be written to it. Choose ~/.config/clash to share one catalog with CFW 0.20.21 and ClashModern.',
                      '直接使用这个目录中的订阅清单并将编辑写入其中？选择 ~/.config/clash 可与 CFW 0.20.21、ClashModern 共用同一份订阅。',
                    ),
                  )) {
                await operate(
                  () => api.call('link-folder', {'path': directory}),
                );
              }
            }
          case 'gui-data':
            await operate(() => api.call('open-folder'));
          case 'gui-logs':
            await operate(() => api.call('open-folder', {'key': 'logs'}));
          case 'parser-log':
          case 'actions-log':
            final output = await api.call(key) as String;
            await showDialog<void>(
              context: nav.currentContext!,
              builder: (c) => AlertDialog(
                title: Text(title),
                content: SizedBox(
                  width: 560,
                  child: SingleChildScrollView(
                    child: SelectableText(
                      output.isEmpty ? tr('No output yet', '暂无输出') : output,
                    ),
                  ),
                ),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.pop(c),
                    child: Text(tr('Close', '关闭')),
                  ),
                ],
              ),
            );
          case 'tray-run':
            await operate(runTrayScript);
          case 'renew-secret':
            if (await confirm(
              tr('Generate a new controller secret?', '重新生成控制器密钥？'),
            )) {
              await operate(() async {
                await api.call(key);
                notify(tr('Done', '已完成'));
              });
            }
          case 'clear-fakeip':
            if (await confirm(
              tr('Clear the fake IP cache?', '清空 Fake IP 缓存？'),
            )) {
              await operate(() async {
                await api.call(key);
                notify(tr('Done', '已完成'));
              });
            }
          case 'clear-dns':
            if (await confirm(
              tr('Clear the DNS cache?', '清空 DNS 缓存？'),
            )) {
              await operate(() async {
                await api.call(key);
                notify(tr('Done', '已完成'));
              });
            }
          default:
            break;
        }
      case 'order':
        final order = [
          ...enhancedTray,
          for (final v in ['icon', 'text', 'speed'])
            if (!enhancedTray.contains(v)) v,
        ];
        final checked = enhancedTray.toSet();
        final selected = await showDialog<String>(
          context: nav.currentContext!,
          builder: (ctx) => StatefulBuilder(
            builder: (ctx, update) => AlertDialog(
              title: Text(title),
              content: SizedBox(
                width: 300,
                height: 164,
                child: ReorderableListView(
                  shrinkWrap: true,
                  onReorderItem: (from, to) => update(() {
                    order.insert(to, order.removeAt(from));
                  }),
                  children: [
                    for (final k in order)
                      CheckboxListTile(
                        key: ValueKey(k),
                        dense: true,
                        controlAffinity: ListTileControlAffinity.leading,
                        title: Text(
                          k == 'icon'
                              ? tr('Icon', '图标')
                              : k == 'speed'
                              ? tr('Speed', '速度')
                              : tr('Text', '文本'),
                        ),
                        value: checked.contains(k),
                        onChanged: (v) => update(() {
                          if (v == true) {
                            checked.add(k);
                          } else {
                            checked.remove(k);
                          }
                        }),
                      ),
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: Text(tr('Cancel', '取消')),
                ),
                TextButton(
                  onPressed: () => Navigator.pop(
                    ctx,
                    order.where(checked.contains).join(','),
                  ),
                  child: Text(tr('Save', '保存')),
                ),
              ],
            ),
          ),
        );
        if (selected != null) setting(key, selected);
      case 'interface':
        final names = (await NetworkInterface.list())
            .map((v) => v.name)
            .toList();
        final v = await showDialog<String>(
          context: nav.currentContext!,
          builder: (ctx) => SimpleDialog(
            title: Text(title),
            children: [
              for (final n in ['', ...names])
                SimpleDialogOption(
                  onPressed: () => Navigator.pop(ctx, n),
                  child: Text(n.isEmpty ? tr('Auto', '自动') : n),
                ),
            ],
          ),
        );
        if (v != null) setting(key, v);
      case 'shortcut':
        await recordShortcut(key, title, value);
      case 'file':
        final v = await showDialog<String>(
          context: nav.currentContext!,
          builder: (c) => SimpleDialog(
            title: Text(title),
            children: [
              SimpleDialogOption(
                onPressed: () => Navigator.pop(c, 'browse'),
                child: Text(tr('Choose file', '选择文件')),
              ),
              SimpleDialogOption(
                onPressed: () => Navigator.pop(c, 'clear'),
                child: Text(tr('Clear', '清空')),
              ),
            ],
          ),
        );
        if (v == 'clear') setting(key, '');
        if (v == 'browse') {
          final f = await openFile();
          if (f != null) setting(key, f.path);
        }
      default:
        final multiline = item['type'] == 'document';
        String? text;
        try {
          text = multiline
              ? await editDocument(
                  title,
                  value.toString(),
                  key.contains('Js') || key == 'pacContentText' ? 'js' : 'yaml',
                )
              : await prompt(title, value.toString());
        } catch (e) {
          notify(e.toString());
          return;
        }
        if (text == null) return;
        if (item['type'] == 'number') {
          final v = int.tryParse(text.trim());
          if (v == null || v < item['min'] || v > item['max']) {
            notify('${item['min']}–${item['max']}');
            return;
          }
          setting(key, v);
        } else {
          setting(key, text);
        }
    }
  }

  Future<String?> editDocument(
    String label,
    String content,
    String ext, {
    bool internal = false,
  }) async {
    if (internal || settings['editor'] == null || settings['editor'] == 'CFW') {
      return prompt(label, content, multi: true);
    }
    final base = Directory('${state['home']}/edits');
    await base.create(recursive: true);
    final work = await base.createTemp('edit-');
    try {
      final file = File('${work.path}/config.$ext');
      await file.writeAsString(content);
      final custom = (settings['editorCustomCommand'] ?? '').toString().trim();
      if (settings['editor'] == 'Custom' && custom.isEmpty) {
        throw StateError(
          tr('Set the custom editor command first.', '请先设置自定义编辑器命令。'),
        );
      }
      final words = RegExp(r'''"([^"]+)"|'([^']+)'|([^\s]+)''')
          .allMatches(custom)
          .map((m) => m[1] ?? m[2] ?? m[3]!)
          .toList();
      String? codeExe;
      if (Platform.isWindows && settings['editor'] == 'Visual Studio Code') {
        for (final root in [
          Platform.environment['LOCALAPPDATA'],
          Platform.environment['ProgramFiles'],
          Platform.environment['ProgramFiles(x86)'],
        ]) {
          if (root == null || root.isEmpty) continue;
          final candidate = File(
            '$root\\Programs\\Microsoft VS Code\\Code.exe',
          );
          final programCandidate = File('$root\\Microsoft VS Code\\Code.exe');
          if (candidate.existsSync()) {
            codeExe = candidate.path;
            break;
          }
          if (programCandidate.existsSync()) {
            codeExe = programCandidate.path;
            break;
          }
        }
      }
      final argv = settings['editor'] == 'Visual Studio Code'
          ? [codeExe ?? 'code', '--wait', file.path]
          : [
              for (final word in words) word.replaceAll('{file}', file.path),
              if (!custom.contains('{file}')) file.path,
            ];
      final useShell = Platform.isWindows && argv.first == 'code';
      if (useShell && RegExp(r'[&|^%<>!"]').hasMatch(file.path)) {
        throw StateError(
          tr(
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
      if (result.exitCode != 0) throw StateError(result.stderr.toString());
      return file.readAsStringSync();
    } finally {
      await work.delete(recursive: true);
    }
  }

  HotKey? decodeShortcut(dynamic value) {
    if (value is! String || value.isEmpty) return null;
    try {
      return HotKey.fromJson(jsonDecode(value) as Json);
    } catch (_) {
      return null;
    }
  }

  String shortcutLabel(dynamic value) =>
      decodeShortcut(value)?.debugName
          .replaceAll(' Left', '')
          .replaceAll(' Right', '') ??
      tr('Record', '录制');
  Future<void> configureShortcuts() async {
    await hotKeyManager.unregisterAll();
    for (final item
        in availableSections
            .expand((g) => List<Json>.from(g['items']))
            .where((v) => v['type'] == 'shortcut' && visibleItem(v))) {
      final key = item['key'] as String,
          hot = decodeShortcut(settings[item['key']]);
      if (hot == null) continue;
      try {
        await hotKeyManager.register(
          hot,
          keyDownHandler: (_) => invokeShortcut(key),
        );
      } catch (e) {
        notify('${caption(item)} · $e');
      }
    }
  }

  Future<void> recordShortcut(String key, String title, dynamic value) async {
    HotKey? recorded = decodeShortcut(value);
    final result = await showDialog<String>(
      context: nav.currentContext!,
      builder: (c) => AlertDialog(
        title: Text(title),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(tr('Press the key combination', '请按下组合键')),
            HotKeyRecorder(
              initalHotKey: recorded,
              onHotKeyRecorded: (hot) => recorded = hot,
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c, 'clear'),
            child: Text(tr('Clear', '清空')),
          ),
          TextButton(
            onPressed: () => Navigator.pop(c),
            child: Text(tr('Cancel', '取消')),
          ),
          TextButton(
            onPressed: () => Navigator.pop(c, 'save'),
            child: Text(tr('Save', '保存')),
          ),
        ],
      ),
    );
    if (result == 'clear') {
      setting(key, '');
      return;
    }
    if (result != 'save' || recorded == null) return;
    if (HotKeyModifier.values.any(
      (m) => m.physicalKeys.contains(recorded!.physicalKey),
    )) {
      return;
    }
    final duplicate = settings.entries.any(
      (e) =>
          e.key != key &&
          e.key.startsWith('shortcut') &&
          decodeShortcut(e.value)?.debugName == recorded!.debugName,
    );
    if (duplicate) {
      notify(tr('This shortcut is already assigned.', '该快捷键已分配。'));
      return;
    }
    setting(key, jsonEncode(recorded!.toJson()));
  }

  void invokeShortcut(String key) {
    switch (key) {
      case 'shortcutSystemProxy':
        operate(() => setProxy(!systemProxy));
      case 'shortcutMixin':
        setting('mixinEnabled', settings['mixinEnabled'] != true);
      case 'shortcutTun':
        final tunOn = settings['tun']?['enable'] == true;
        if (!tunOn && !canTurnTunOn(serviceHealthy: serviceHealthy)) {
          notify(
            tr(
              'To enable this mode, please install Service Mode first!',
              '启用此模式前，请先安装服务模式。',
            ),
          );
          return;
        }
        setting('tun', {
          ...?settings['tun'] as Json?,
          'enable': !tunOn,
        });
      case 'shortcutGlobalMode':
        setting('mode', 'global');
      case 'shortcutDirectMode':
        setting('mode', 'direct');
      case 'shortcutRuleMode':
        setting('mode', 'rule');
      case 'shortcutScriptMode':
        if (hidden) _showFromTray();
        scriptDialog();
      case 'shortcutRunTrayScript':
        operate(runTrayScript);
      case 'shortcutShowHideDashboard':
        if (hidden) {
          _showFromTray();
        } else {
          hidden = true;
          windowManager.hide();
        }
    }
  }

  Future<void> runTrayScript() async {
    trayScriptText = (await api.call('tray-run')).toString();
    if (Platform.isWindows) await refreshTrayIcon();
  }

  Future<void> closeNormally() async {
    if (settings['lightweightMode'] == true && serviceHealthy) {
      try {
        await api.call('detach-service');
      } catch (e) {
        // A detach refusal (for example while PAC is being served) must not
        // block quitting: the bridge cleans up the proxy and PAC on exit.
        notify(e.toString());
      }
    }
    await exitClient();
  }

  List<String> get enhancedTray => (settings['trayOrders'] ?? '')
      .toString()
      .split(RegExp('[, ]+'))
      .where((s) => s.isNotEmpty)
      .toList();
  Future<void> refreshTrayIcon() async {
    trayNeedsPaint = true;
    if (paintingTray) return;
    paintingTray = true;
    try {
      while (trayNeedsPaint &&
          mounted &&
          !exiting &&
          settings['hideTrayIcon'] != true) {
        trayNeedsPaint = false;
        await paintTrayIcon();
      }
    } finally {
      paintingTray = false;
    }
  }

  Future<ui.Image> getTrayArtwork(String custom) async {
    if (trayArtwork != null && trayArtworkPath == custom) return trayArtwork!;
    Uint8List bytes;
    try {
      if (custom.isEmpty) {
        bytes = (await rootBundle.load('assets/cfw.png')).buffer.asUint8List();
      } else {
        bytes = await File(custom).readAsBytes();
        if (bytes.length >= 22 &&
            bytes[0] == 0 &&
            bytes[1] == 0 &&
            bytes[2] == 1) {
          final view = ByteData.sublistView(bytes);
          Uint8List? frame;
          for (var i = 0; i < view.getUint16(4, Endian.little); i++) {
            final entry = 6 + i * 16;
            if (entry + 16 > bytes.length) break;
            final offset = view.getUint32(entry + 12, Endian.little),
                length = view.getUint32(entry + 8, Endian.little);
            if (length > 8 &&
                offset + length <= bytes.length &&
                bytes[offset] == 137 &&
                bytes[offset + 1] == 80) {
              frame = Uint8List.sublistView(bytes, offset, offset + length);
              break;
            }
          }
          if (frame != null) bytes = frame;
        }
      }
      final codec = await ui.instantiateImageCodec(
        bytes,
        targetWidth: 48,
        targetHeight: 48,
      );
      try {
        final frame = await codec.getNextFrame();
        trayArtwork?.dispose();
        trayArtwork = frame.image;
      } finally {
        codec.dispose();
      }
      trayArtworkPath = custom;
      return trayArtwork!;
    } catch (_) {
      if (custom.isNotEmpty) return getTrayArtwork('');
      rethrow;
    }
  }

  Future<void> paintTrayIcon() async {
    final custom =
        settings[systemProxy ? 'iconSystemProxy' : 'iconDefault'] as String? ??
        '';
    var path = Platform.isWindows
        ? (custom.isEmpty ? 'assets/cfw.ico' : custom)
        : 'assets/cfw.png';
    if (Platform.isWindows) {
      final text = (settings['trayText'] ?? '').toString().isNotEmpty
          ? settings['trayText'] as String
          : trayScriptText;
      final parts = enhancedTray
          .where((v) => v != 'text' || text.isNotEmpty)
          .toList();
      if (settings['useModeIcons'] == true) {
        final index = parts.indexOf('icon');
        if (index >= 0) {
          parts[index] = 'mode';
        } else if (parts.isEmpty) {
          parts.add('mode');
        }
      }
      final hasError = state['connected'] != true || activeAlert != null;
      final tunActive = settings['tun']?['enable'] == true;
      final modeChar = (settings['mode'] as String? ?? 'rule')
          .substring(0, 1)
          .toUpperCase();
      final stateKey =
          '$hasError|$tunActive|$systemProxy|$modeChar|$text|${parts.join(',')}';
      if (custom.isEmpty &&
          state['home'] != null &&
          !parts.contains('speed') &&
          stateKey == lastTrayStateKey) {
        return;
      }
      lastTrayStateKey = stateKey;
      if (custom.isEmpty && state['home'] != null && parts.every((v) => v == 'icon')) {
        final recorder = ui.PictureRecorder(), canvas = Canvas(recorder);
        final accent = hasError
            ? const Color(0xffd33928)
            : tunActive
            ? const Color(0xff16a34a)
            : systemProxy
            ? const Color(0xff3482ff)
            : const Color(0xff6b7280);
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            const Rect.fromLTWH(2, 2, 60, 60),
            const Radius.circular(13.2),
          ),
          Paint()..color = accent,
        );
        final diamond = Path()
          ..moveTo(32, 15.2)
          ..lineTo(17.6, 33.2)
          ..lineTo(32, 48.8)
          ..lineTo(46.4, 33.2)
          ..close();
        canvas.drawPath(
          diamond,
          Paint()
            ..color = Colors.white
            ..style = PaintingStyle.stroke
            ..strokeWidth = 6.2
            ..strokeJoin = StrokeJoin.round
            ..strokeCap = StrokeCap.round,
        );
        final badgeText = hasError
            ? '!'
            : tunActive
            ? 'T'
            : modeChar;
        final badgeColor = hasError
            ? const Color(0xffd33928)
            : tunActive
            ? const Color(0xff16a34a)
            : const Color(0xff1f2937);
        const center = Offset(49, 49);
        canvas.drawCircle(center, 14, Paint()..color = Colors.white);
        canvas.drawCircle(center, 11.5, Paint()..color = badgeColor);
        final bp = TextPainter(
          text: TextSpan(
            text: badgeText,
            style: const TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w800,
              color: Colors.white,
              height: 1.0,
            ),
          ),
          textDirection: TextDirection.ltr,
        )..layout();
        bp.paint(
          canvas,
          Offset(center.dx - bp.width / 2, center.dy - bp.height / 2),
        );
        bp.dispose();
        final picture = recorder.endRecording();
        final image = await picture.toImage(64, 64);
        final png = await image.toByteData(format: ui.ImageByteFormat.png);
        image.dispose();
        picture.dispose();
        if (png != null) {
          final data = ByteData(22)
            ..setUint16(2, 1, Endian.little)
            ..setUint16(4, 1, Endian.little)
            ..setUint8(6, 64)
            ..setUint8(7, 64)
            ..setUint16(10, 1, Endian.little)
            ..setUint16(12, 32, Endian.little)
            ..setUint32(14, png.lengthInBytes, Endian.little)
            ..setUint32(18, 22, Endian.little);
          final icon = File('${state['home']}/tray-status.ico');
          await icon.writeAsBytes([
            ...data.buffer.asUint8List(),
            ...png.buffer.asUint8List(png.offsetInBytes, png.lengthInBytes),
          ]);
          path = icon.path;
        }
      } else if (parts.any((v) => v != 'icon')) {
        final recorder = ui.PictureRecorder(), canvas = Canvas(recorder);
        if (settings['trayColorTransparent'] != true) {
          canvas.drawColor(const Color(0xffeeeeee), BlendMode.src);
        }
        final rgb =
            int.tryParse(
              (settings['trayColorForeground'] ?? '#202020')
                  .toString()
                  .replaceFirst('#', ''),
              radix: 16,
            ) ??
            0x202020;
        final painters = <String, TextPainter>{};
        for (final id in parts.where((v) => v != 'icon')) {
          painters[id] = TextPainter(
            text: TextSpan(
              text: id == 'speed'
                  ? traffic(down).split(' ').first
                  : id == 'mode'
                  ? (settings['mode'] as String? ?? 'rule')
                        .substring(0, 1)
                        .toUpperCase()
                  : text,
              style: TextStyle(fontSize: 30, color: Color(0xff000000 | rgb)),
            ),
            textDirection: TextDirection.ltr,
          )..layout();
        }
        final art = parts.contains('icon')
            ? await getTrayArtwork(custom)
            : null;
        final width =
            parts.fold<double>(
              0,
              (sum, id) => sum + (id == 'icon' ? 40 : painters[id]!.width),
            ) +
            4 * (parts.length - 1);
        final scale = (60 / width).clamp(.01, 1.0);
        canvas.translate((64 - width * scale) / 2, 32);
        canvas.scale(scale);
        for (final id in parts) {
          if (id == 'icon' && art != null) {
            canvas.drawImageRect(
              art,
              Rect.fromLTWH(0, 0, art.width.toDouble(), art.height.toDouble()),
              const Rect.fromLTWH(0, -20, 40, 40),
              Paint()..filterQuality = FilterQuality.medium,
            );
            canvas.translate(44, 0);
          } else {
            final label = painters[id]!;
            label.paint(canvas, Offset(0, -label.height / 2));
            canvas.translate(label.width + 4, 0);
          }
        }
        for (final painter in painters.values) {
          painter.dispose();
        }
        final picture = recorder.endRecording();
        final image = await picture.toImage(64, 64);
        final png = await image.toByteData(format: ui.ImageByteFormat.png);
        image.dispose();
        picture.dispose();
        if (png != null) {
          final data = ByteData(22)
            ..setUint16(2, 1, Endian.little)
            ..setUint16(4, 1, Endian.little)
            ..setUint8(6, 64)
            ..setUint8(7, 64)
            ..setUint16(10, 1, Endian.little)
            ..setUint16(12, 32, Endian.little)
            ..setUint32(14, png.lengthInBytes, Endian.little)
            ..setUint32(18, 22, Endian.little);
          final icon = File('${state['home']}/tray-status.ico');
          await icon.writeAsBytes([
            ...data.buffer.asUint8List(),
            ...png.buffer.asUint8List(png.offsetInBytes, png.lengthInBytes),
          ]);
          path = icon.path;
        }
      }
      if (exiting || settings['hideTrayIcon'] == true) return;
      await trayManager.setIcon(path);
      await trayManager.setToolTip(
        [
          if (text.isNotEmpty) text,
          'Clash for Windows',
          if (enhancedTray.contains('speed'))
            '↑ ${traffic(up)}/s  ↓ ${traffic(down)}/s',
        ].join(' · '),
      );
    } else {
      await trayManager.setIcon(path);
    }
  }

  Future<void> refreshTrayMenu() async {
    final entries = <MenuItem>[
      MenuItem(key: 'show', label: tr('Open', '打开')),
      MenuItem(key: 'proxy', label: tr('Toggle system proxy', '切换系统代理')),
    ];
    if (Platform.isWindows && settings['trayProxiesStyle'] != 'hidden') {
      try {
        final proxies = (await api.call('proxies'))['proxies'] as Json;
        final sets = <MenuItem>[];
        for (final group in proxies.entries.where(
          (e) => e.value['type'] == 'Selector',
        )) {
          final nodes = <MenuItem>[];
          for (final name in group.value['all']) {
            final history = proxies[name]?['history'] as List? ?? [];
            final delay = history.isEmpty ? null : history.last['delay'];
            nodes.add(
              MenuItem.checkbox(
                key: 'choice:${jsonEncode([group.key, name])}',
                checked: name == group.value['now'],
                label:
                    '$name${delay != null && settings['showTrayProxyDelayIndicator'] == true ? ' · $delay ms' : ''}',
              ),
            );
          }
          sets.add(
            MenuItem.submenu(
              label: group.key,
              submenu: Menu(items: nodes),
            ),
          );
        }
        if (sets.isNotEmpty) {
          if (settings['trayProxiesStyle'] == 'default') {
            entries.addAll(sets);
          } else {
            entries.add(
              MenuItem.submenu(
                label: tr('Proxies', '代理'),
                submenu: Menu(items: sets),
              ),
            );
          }
        }
      } catch (_) {}
    }
    entries.addAll([
      MenuItem.separator(),
      MenuItem(key: 'exit', label: tr('Quit', '退出')),
    ]);
    await trayManager.setContextMenu(Menu(items: entries));
  }

  Future<void> editProvider() async {
    try {
      final providers = (await api.call('providers'))['providers'] as Json;
      final selected = await showDialog<String>(
        context: nav.currentContext!,
        builder: (c) => SimpleDialog(
          title: Text(tr('Providers', '提供者')),
          children: [
            if (providers.isEmpty)
              Padding(
                padding: const EdgeInsets.all(16),
                child: Text(tr('No providers', '暂无提供者')),
              ),
            for (final name in providers.keys)
              SimpleDialogOption(
                onPressed: () => Navigator.pop(c, name),
                child: Text(name),
              ),
          ],
        ),
      );
      if (selected == null) return;
      final old = await api.call('provider-read', {'name': selected}) as String;
      final changed = await editDocument(
        selected,
        old,
        'yaml',
        internal: settings['editProfileWithCFWEditor'] == true,
      );
      if (changed != null) {
        await operate(
          () => api.call('provider-write', {'name': selected, 'text': changed}),
        );
      }
    } catch (e) {
      notify(e.toString());
    }
  }

  void updateTopProxyGroup(List<MapEntry<String, dynamic>> entries) {
    if (entries.isEmpty) return;
    var best = 0;
    for (var i = 0; i < entries.length; i++) {
      final ctx = proxyAnchors[entries[i].key]?.currentContext;
      final ro = ctx?.findRenderObject();
      if (ro is RenderBox && ro.attached) {
        final dy = ro.localToGlobal(Offset.zero).dy;
        if (dy <= 140) best = i;
      }
    }
    if (best != topProxyGroupIndex) {
      repaint(() => topProxyGroupIndex = best);
    }
  }

  Widget proxies() {
    final mode = (settings['mode'] ?? 'rule').toString();
    final globalOrder = (groups['GLOBAL']?['all'] as List? ?? const [])
        .map((e) => e.toString())
        .toList();
    final orderedKeys = <String>[
      for (final k in globalOrder)
        if (groups.containsKey(k)) k,
      for (final k in groups.keys)
        if (!globalOrder.contains(k)) k,
    ];
    final entries = orderedKeys
        .map((k) => MapEntry(k, groups[k]))
        .where(
          (e) =>
              e.value is Map &&
              e.value['all'] is List &&
              e.value['hidden'] != true &&
              (mode == 'global'
                  ? e.key == 'GLOBAL'
                  : mode == 'direct'
                  ? false
                  : e.key != 'GLOBAL') &&
              (settings['hideUnselectableGroup'] != true ||
                  e.value['type'] == 'Selector'),
        )
        .toList();
    final filter = showProxySearch && settings['showProxyFilter'] != false
        ? proxyNeedle.toLowerCase()
        : '';
    int latency(String n) {
      final h = groups[n]?['history'] as List? ?? [];
      if (h.isEmpty) return 0;
      final last = (h.last['delay'] as num?)?.toInt() ?? 0;
      if (settings['proxyDelayType'] != 'mean') return last;
      final mean = h.last['meanDelay'] as num?;
      if (mean != null) return mean.round();
      if (h.length < 2 || last == 0) return last;
      final prev = (h[h.length - 2]['delay'] as num?)?.toInt() ?? 0;
      return prev == 0 ? last : ((prev + last) / 2).round();
    }

    List<String> members(MapEntry<String, dynamic> g) {
      final list = List<String>.from(g.value['all']).where((n) {
        if (!(n.toLowerCase().contains(filter) ||
            g.key.toLowerCase().contains(filter))) {
          return false;
        }
        if (hideTimeoutGroups.contains(g.key)) {
          final h = groups[n]?['history'] as List? ?? [];
          if (h.isNotEmpty && ((h.last['delay'] as num?)?.toInt() ?? 0) == 0) {
            return false;
          }
        }
        return true;
      }).toList();
      switch (settings['proxyOrder']) {
        case 'latency':
          list.sort(
            (a, b) => (latency(a) == 0 ? 999999 : latency(a)).compareTo(
              latency(b) == 0 ? 999999 : latency(b),
            ),
          );
        case 'alphabet':
          list.sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
      }
      return list;
    }

    // Geometry shared by the tile layout and the jump estimator below.
    const listPadding = EdgeInsets.fromLTRB(24, 8, 26, 65);
    final isCompactDensity = proxyDensity == 'compact';
    final tileHeight = isCompactDensity ? 42.0 : 54.0;
    const tilePadV = 4.0;
    const tilePadH = 6.0;
    final tilePitch = tileHeight + tilePadV * 2;
    const tileGapX = tilePadH * 2;
    var cols = 1;

    // Height of a group header, measured from any group that is currently
    // inflated. Headers use a fixed single-line layout, so one sample covers
    // every group in the current state.
    double headerExtent() {
      for (final g in entries) {
        final ro = proxyAnchors[g.key]?.currentContext?.findRenderObject();
        if (ro is! RenderBox || !ro.attached || !ro.hasSize) continue;
        if (collapsedGroups.contains(g.key)) return ro.size.height;
        final rows = (members(g).length / cols).ceil();
        if (rows == 0) return ro.size.height;
        final header = ro.size.height - rows * tilePitch;
        if (header > 0) return header;
      }
      return 42;
    }

    // Content-space offset of a group header, from the list padding and the
    // measured/estimated extents of the groups before it.
    double estimateGroupOffset(String name) {
      final header = headerExtent();
      var offset = listPadding.top;
      for (final g in entries) {
        if (!(members(g).isNotEmpty || filter.isEmpty)) continue;
        if (g.key == name) break;
        offset += collapsedGroups.contains(g.key)
            ? header
            : header + (members(g).length / cols).ceil() * tilePitch;
      }
      return offset;
    }

    void jump(String name, [int? groupIndex]) {
      final index = groupIndex ?? entries.indexWhere((e) => e.key == name);
      void blink() {
        if (index < 0 || !mounted) return;
        blinkTimer?.cancel();
        repaint(() => blinkingGroupIndex = index);
        blinkTimer = Timer(const Duration(milliseconds: 300), () {
          if (mounted) repaint(() => blinkingGroupIndex = null);
        });
      }

      repaint(() => collapsedGroups.remove(name));
      final key = proxyAnchors.putIfAbsent(name, GlobalKey.new);

      // Groups farther than the viewport cache extent have no element yet
      // (ListView inflates children lazily), so `ensureVisible` would be a
      // silent no-op. Jump to the estimated offset first, then snap to the
      // real anchor once it has been built (flutter/flutter#166703).
      var attempts = 4;
      void settle() {
        if (!mounted) return;
        final target = key.currentContext;
        if (target != null) {
          Scrollable.ensureVisible(
            target,
            duration: const Duration(milliseconds: 160),
          ).whenComplete(blink);
          return;
        }
        if (!proxyScroll.hasClients || attempts-- <= 0) {
          blink();
          return;
        }
        final position = proxyScroll.position;
        proxyScroll.jumpTo(
          estimateGroupOffset(name)
              .clamp(position.minScrollExtent, position.maxScrollExtent),
        );
        WidgetsBinding.instance.addPostFrameCallback((_) => settle());
      }

      if (key.currentContext != null) {
        settle();
      } else if (entries.any((e) => e.key == name) && proxyScroll.hasClients) {
        final position = proxyScroll.position;
        proxyScroll.jumpTo(
          estimateGroupOffset(name)
              .clamp(position.minScrollExtent, position.maxScrollExtent),
        );
        WidgetsBinding.instance.addPostFrameCallback((_) => settle());
      } else {
        blink();
      }
    }

    Future<void> menu(String n, Offset pos) async {
      final box =
          nav.currentState!.overlay!.context.findRenderObject() as RenderBox;
      final result = await showMenu<String>(
        context: nav.currentContext!,
        position: RelativeRect.fromRect(
          box.globalToLocal(pos) & Size.zero,
          Offset.zero & box.size,
        ),
        items: [
          if (entries.any((e) => e.key == n))
            PopupMenuItem(
              value: 'group',
              child: Text(tr('Go to group', '转到代理组')),
            ),
          PopupMenuItem(
            value: 'connections',
            child: Text(tr('Show connections', '显示连接')),
          ),
          PopupMenuItem(value: 'action', child: Text(tr('Run script', '运行脚本'))),
        ],
      );
      if (result == 'connections') {
        search.text = n;
        needle = n;
        connOffset = 0;
        repaint(() => page = 4);
        poll();
      }
      if (result == 'action') {
        await operate(
          () => api.call('run-action', {'key': 'proxy', 'name': n}),
        );
      }
      if (result == 'group') jump(n);
    }

    Future<void> test(String name) async {
      repaint(() => testingNodes.add(name));
      try {
        await api.call('delay', {'name': name});
        groups = (await api.call('proxies'))['proxies'] as Json;
      } catch (e) {
        notify(e.toString());
      } finally {
        if (mounted) repaint(() => testingNodes.remove(name));
      }
    }

    Widget icon(IconData glyph, String label, VoidCallback action) => SizedBox(
      width: 30,
      height: 30,
      child: IconButton(
        tooltip: label,
        padding: EdgeInsets.zero,
        icon: Icon(glyph, size: 17),
        onPressed: action,
      ),
    );
    return Column(
      children: [
        pageHeader(
          padding: 12,
          child: LayoutBuilder(
            builder: (_, b) => Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 600),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    for (final v in ['global', 'rule', 'direct', 'script'])
                      SizedBox(
                        width: (b.maxWidth / 4 - 8).clamp(45, 120),
                        height: 40,
                        child: Material(
                          elevation: 2,
                          color: mode == v
                              ? (Theme.of(nav.currentContext!).brightness ==
                                        Brightness.dark
                                    ? const Color(0xff3aa1cc)
                                    : const Color(0xff4c4b4b))
                              : Theme.of(nav.currentContext!).brightness ==
                                    Brightness.dark
                              ? const Color(0xff42424e)
                              : Colors.white,
                          borderRadius: BorderRadius.circular(6),
                          child: InkWell(
                            onTap: () => v == 'script'
                                ? scriptDialog()
                                : setting('mode', v),
                            child: Center(
                              child: Text(
                                zh
                                    ? optionLabel(v)
                                    : v[0].toUpperCase() + v.substring(1),
                                style: TextStyle(
                                  fontSize: 19.2,
                                  color: mode == v ? Colors.white : null,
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
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 6, 16, 6),
          child: Row(
            children: [
              Expanded(
                child: SizedBox(
                  height: 32,
                  child: TextField(
                    controller: proxySearch,
                    onChanged: (v) => repaint(() {
                      proxyNeedle = v;
                      showProxySearch = v.isNotEmpty;
                    }),
                    decoration: InputDecoration(
                      isDense: true,
                      hintText: tr('Filter nodes or groups', '筛选节点或分组'),
                      prefixIcon: const Icon(Icons.search, size: 16),
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 6,
                      ),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(4),
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              OutlinedButton.icon(
                icon: const Icon(Icons.sort, size: 15),
                label: Text(
                  settings['proxyOrder'] == 'latency'
                      ? tr('Latency', '延迟')
                      : settings['proxyOrder'] == 'alphabet'
                      ? tr('Name', '名称')
                      : tr('Default', '默认'),
                ),
                onPressed: () {
                  final cur = (settings['proxyOrder'] ?? 'default').toString();
                  final next = cur == 'default'
                      ? 'latency'
                      : cur == 'latency'
                      ? 'alphabet'
                      : 'default';
                  setting('proxyOrder', next);
                },
              ),
              const SizedBox(width: 6),
              OutlinedButton.icon(
                icon: const Icon(Icons.bolt, size: 15),
                label: Text(tr('Test All', '全部测速')),
                onPressed: busy || entries.isEmpty
                    ? null
                    : () async {
                        for (final g in entries) {
                          final names = List<String>.from(
                            g.value['all'] as List,
                          );
                          repaint(() => testingNodes.addAll(names));
                          try {
                            await api.call('group-delay', {'name': g.key});
                          } catch (_) {
                          } finally {
                            if (mounted) {
                              repaint(() => testingNodes.removeAll(names));
                            }
                          }
                        }
                        try {
                          groups =
                              (await api.call('proxies'))['proxies'] as Json;
                          if (mounted) repaint(() {});
                        } catch (_) {}
                      },
              ),
              const SizedBox(width: 6),
              OutlinedButton(
                onPressed: () => repaint(
                  () => proxyDensity =
                      isCompactDensity ? 'comfortable' : 'compact',
                ),
                child: Text(
                  isCompactDensity
                      ? tr('Compact', '紧凑')
                      : tr('Comfort', '舒适'),
                ),
              ),
            ],
          ),
        ),
        Expanded(
          child: LayoutBuilder(
            builder: (ctx, b) {
              final panel = Theme.of(ctx).brightness == Brightness.dark
                  ? const Color(0xff44444b)
                  : const Color(0xfff3f3f3);
              final rawWidth = (settings['proxyItemWidth'] as num? ?? 290)
                  .toDouble();
              final itemWidth = isCompactDensity
                  ? rawWidth.clamp(150.0, 190.0)
                  : rawWidth.clamp(250.0, 420.0);
              final contentWidth = (b.maxWidth - listPadding.horizontal).clamp(
                1.0,
                double.infinity,
              );
              cols = (contentWidth / (itemWidth + tileGapX)).floor().clamp(
                1,
                24,
              );
              final card = (contentWidth - tileGapX * cols) / cols;
              return Stack(
                children: [
                  if (entries.isEmpty && mode != 'direct')
                    Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            tr('No proxy group in this profile', '此配置中没有代理组'),
                            style: const TextStyle(
                              fontSize: 22,
                              color: Colors.grey,
                            ),
                          ),
                          TextButton(
                            onPressed: () {
                              repaint(() => page = 2);
                              loadProfileTimes();
                            },
                            child: Text(
                              tr(
                                'Go to Profiles to import/switch a profile',
                                '前往配置页导入或切换配置',
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  if (entries.isNotEmpty)
                    NotificationListener<ScrollNotification>(
                      onNotification: (_) {
                        updateTopProxyGroup(entries);
                        return false;
                      },
                      child: ListView(
                        controller: proxyScroll,
                        padding: listPadding,
                        children: [
                          for (final (gi, g) in entries.indexed)
                            if (members(g).isNotEmpty || filter.isEmpty)
                              Column(
                                key: proxyAnchors.putIfAbsent(
                                  g.key,
                                  GlobalKey.new,
                                ),
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  AnimatedOpacity(
                                    opacity: blinkingGroupIndex == gi
                                        ? 0.1
                                        : 1.0,
                                    duration: const Duration(milliseconds: 120),
                                    child: InkWell(
                                      borderRadius: BorderRadius.circular(5),
                                      hoverColor:
                                          Theme.of(ctx).brightness ==
                                              Brightness.dark
                                          ? const Color(0xff606068)
                                          : const Color(0xfff1f1f1),
                                      onTap: () => repaint(
                                        () => collapsedGroups.contains(g.key)
                                            ? collapsedGroups.remove(g.key)
                                            : collapsedGroups.add(g.key),
                                      ),
                                      child: Padding(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 10,
                                          vertical: 6,
                                        ),
                                        child: Row(
                                          children: [
                                            Flexible(
                                              child: Text(
                                                g.key,
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                                style: const TextStyle(
                                                  fontSize: 17,
                                                ),
                                              ),
                                            ),
                                            const SizedBox(width: 8),
                                            Container(
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                    horizontal: 4,
                                                  ),
                                              decoration: BoxDecoration(
                                                color:
                                                    g.value['type'] ==
                                                        'Selector'
                                                    ? const Color(0xff41b883)
                                                    : Theme.of(ctx)
                                                              .brightness ==
                                                          Brightness.dark
                                                    ? const Color(0xff5c5c5c)
                                                    : const Color(0xff929292),
                                                borderRadius:
                                                    BorderRadius.circular(3),
                                              ),
                                              child: Text(
                                                (g.value['type'] ?? '')
                                                        .toString()
                                                        .isEmpty
                                                    ? ''
                                                    : (g.value['type'] ?? '')
                                                          .toString()[0],
                                                style: const TextStyle(
                                                  fontSize: 10,
                                                  color: Colors.white,
                                                ),
                                              ),
                                            ),
                                            const SizedBox(width: 9),
                                            Expanded(
                                              child: Text(
                                                g.value['now'] ?? '',
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                                style: const TextStyle(
                                                  fontSize: 13,
                                                ),
                                              ),
                                            ),
                                            if (!collapsedGroups.contains(
                                              g.key,
                                            ))
                                              icon(
                                                Icons.travel_explore,
                                                tr(
                                                  'Scroll to selected proxy',
                                                  '定位到所选代理',
                                                ),
                                                () {
                                                  repaint(
                                                    () => collapsedGroups
                                                        .remove(g.key),
                                                  );
                                                  WidgetsBinding.instance
                                                      .addPostFrameCallback((
                                                        _,
                                                      ) {
                                                        final c =
                                                            nodeAnchors['${g.key}\n${g.value['now'] ?? ''}']
                                                                ?.currentContext;
                                                        if (c != null) {
                                                          Scrollable.ensureVisible(
                                                            c,
                                                          );
                                                        }
                                                      });
                                                },
                                              ),
                                            icon(
                                              Icons.sort,
                                              tr('Sort by latency', '按延迟排序'),
                                              () => setting(
                                                'proxyOrder',
                                                settings['proxyOrder'] ==
                                                        'latency'
                                                    ? 'default'
                                                    : 'latency',
                                              ),
                                            ),
                                            icon(
                                              hideTimeoutGroups.contains(g.key)
                                                  ? Icons.report_off
                                                  : Icons.report,
                                              tr(
                                                'Show/Hide timed-out proxies',
                                                '显示或隐藏超时节点',
                                              ),
                                              () => repaint(
                                                () =>
                                                    hideTimeoutGroups.contains(
                                                      g.key,
                                                    )
                                                    ? hideTimeoutGroups.remove(
                                                        g.key,
                                                      )
                                                    : hideTimeoutGroups.add(
                                                        g.key,
                                                      ),
                                              ),
                                            ),
                                            icon(
                                              Icons.network_check,
                                              tr('Test latency', '测试延迟'),
                                              () async {
                                                final names = List<String>.from(
                                                  g.value['all'] as List,
                                                );
                                                repaint(
                                                  () => testingNodes.addAll(
                                                    names,
                                                  ),
                                                );
                                                try {
                                                  await api.call(
                                                    'group-delay',
                                                    {'name': g.key},
                                                  );
                                                  groups =
                                                      (await api.call(
                                                            'proxies',
                                                          ))['proxies']
                                                          as Json;
                                                } catch (e) {
                                                  notify(e.toString());
                                                } finally {
                                                  if (mounted) {
                                                    repaint(
                                                      () => testingNodes
                                                          .removeAll(names),
                                                    );
                                                  }
                                                }
                                              },
                                            ),
                                            if (mode != 'global')
                                              icon(
                                                collapsedGroups.contains(g.key)
                                                    ? Icons.visibility_off
                                                    : Icons.visibility,
                                                tr(
                                                  'Show/hide proxies',
                                                  '展开或收起代理',
                                                ),
                                                () => repaint(
                                                  () =>
                                                      collapsedGroups.contains(
                                                        g.key,
                                                      )
                                                      ? collapsedGroups.remove(
                                                          g.key,
                                                        )
                                                      : collapsedGroups.add(
                                                          g.key,
                                                        ),
                                                ),
                                              ),
                                          ],
                                        ),
                                      ),
                                    ),
                                  ),
                                  if (!collapsedGroups.contains(g.key))
                                    Wrap(
                                      children: [
                                        for (final n in members(g))
                                          Padding(
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: tilePadH,
                                              vertical: tilePadV,
                                            ),
                                            child: SizedBox(
                                              key: nodeAnchors.putIfAbsent(
                                                '${g.key}\n$n',
                                                GlobalKey.new,
                                              ),
                                              width: card,
                                              height: tileHeight,
                                              child: Row(
                                                children: [
                                                  Container(
                                                    width: 4,
                                                    margin:
                                                        const EdgeInsets.symmetric(
                                                          vertical: 1,
                                                        ),
                                                    decoration: BoxDecoration(
                                                      color: g.value['now'] == n
                                                          ? (Theme.of(
                                                                      ctx,
                                                                    ).brightness ==
                                                                    Brightness
                                                                        .dark
                                                                ? const Color(
                                                                    0xff00aa00,
                                                                  )
                                                                : const Color(
                                                                    0xff41b883,
                                                                  ))
                                                          : (Theme.of(
                                                                      ctx,
                                                                    ).brightness ==
                                                                    Brightness
                                                                        .dark
                                                                ? const Color(
                                                                    0x2fc7c7c7,
                                                                  )
                                                                : const Color(
                                                                    0x2f4b4b4b,
                                                                  )),
                                                      borderRadius:
                                                          BorderRadius.circular(
                                                            4,
                                                          ),
                                                    ),
                                                  ),
                                                  const SizedBox(width: 4),
                                                  Expanded(
                                                    child: Material(
                                                      color: panel,
                                                      borderRadius:
                                                          BorderRadius.circular(
                                                            3,
                                                          ),
                                                      child: InkWell(
                                                        onTap:
                                                            g.value['type'] ==
                                                                'Selector'
                                                            ? () => operate(
                                                                () => api.call(
                                                                  'choice',
                                                                  {
                                                                    'group':
                                                                        g.key,
                                                                    'choice': n,
                                                                  },
                                                                ),
                                                              )
                                                            : null,
                                                        onSecondaryTapDown:
                                                            (e) => menu(
                                                              n,
                                                              e.globalPosition,
                                                            ),
                                                        child: Padding(
                                                          padding:
                                                              const EdgeInsets.only(
                                                                left: 10,
                                                              ),
                                                          child: Row(
                                                            children: [
                                                              Expanded(
                                                                child: Builder(
                                                                  builder: (_) {
                                                                    final pInfo =
                                                                        groups[n]
                                                                            as Map? ??
                                                                        const {};
                                                                    final pType =
                                                                        (pInfo['type'] ??
                                                                                '')
                                                                            .toString();
                                                                    final pNow =
                                                                        (pInfo['now'] ??
                                                                                '')
                                                                            .toString();
                                                                    final subtitle =
                                                                        pNow.isNotEmpty
                                                                        ? '$pType - $pNow'
                                                                        : pType;
                                                                    return Column(
                                                                      mainAxisAlignment:
                                                                          MainAxisAlignment
                                                                              .center,
                                                                      crossAxisAlignment:
                                                                          CrossAxisAlignment
                                                                              .start,
                                                                      children: [
                                                                        Text(
                                                                          n,
                                                                          maxLines:
                                                                              1,
                                                                          overflow:
                                                                              TextOverflow.ellipsis,
                                                                          style: const TextStyle(
                                                                            fontSize:
                                                                                15,
                                                                          ),
                                                                        ),
                                                                        Row(
                                                                          children: [
                                                                            Flexible(
                                                                              child: Text(
                                                                                subtitle,
                                                                                maxLines: 1,
                                                                                overflow: TextOverflow.ellipsis,
                                                                                style: const TextStyle(fontSize: 12, color: Colors.grey),
                                                                              ),
                                                                            ),
                                                                            if (pInfo['udp'] ==
                                                                                true)
                                                                              Container(
                                                                                margin: const EdgeInsets.only(left: 6),
                                                                                padding: const EdgeInsets.symmetric(horizontal: 4),
                                                                                decoration: BoxDecoration(
                                                                                  border: Border.all(color: Colors.grey.withValues(alpha: .55)),
                                                                                  borderRadius: BorderRadius.circular(3),
                                                                                ),
                                                                                child: const Text(
                                                                                  'UDP',
                                                                                  style: TextStyle(fontSize: 10, color: Colors.grey),
                                                                                ),
                                                                              ),
                                                                          ],
                                                                        ),
                                                                      ],
                                                                    );
                                                                  },
                                                                ),
                                                              ),
                                                              Builder(
                                                                builder: (_) {
                                                                  final pInfo =
                                                                      groups[n]
                                                                          as Map? ??
                                                                      const {};
                                                                  final pType =
                                                                      (pInfo['type'] ??
                                                                              '')
                                                                          .toString();
                                                                  final builtin =
                                                                      const {
                                                                        'DIRECT',
                                                                        'REJECT',
                                                                        'COMPATIBLE',
                                                                        'PASS',
                                                                      }.contains(
                                                                        n,
                                                                      ) ||
                                                                      const {
                                                                        'Direct',
                                                                        'Reject',
                                                                        'Compatible',
                                                                        'Pass',
                                                                      }.contains(
                                                                        pType,
                                                                      );
                                                                  final hist =
                                                                      pInfo['history']
                                                                          as List? ??
                                                                      [];
                                                                  final d =
                                                                      latency(
                                                                        n,
                                                                      );
                                                                  final dark =
                                                                      Theme.of(
                                                                        ctx,
                                                                      ).brightness ==
                                                                      Brightness
                                                                          .dark;
                                                                  final timedOut =
                                                                      hist.isNotEmpty &&
                                                                      d == 0;
                                                                  if (builtin &&
                                                                      d == 0 &&
                                                                      !timedOut) {
                                                                    return const SizedBox(
                                                                      width: 8,
                                                                    );
                                                                  }
                                                                  return InkWell(
                                                                    onTap:
                                                                        builtin
                                                                        ? null
                                                                        : () => test(
                                                                            n,
                                                                          ),
                                                                    child: Padding(
                                                                      padding:
                                                                          const EdgeInsets.all(
                                                                            8,
                                                                          ),
                                                                      child: Text(
                                                                        testingNodes.contains(
                                                                              n,
                                                                            )
                                                                            ? '- ms'
                                                                            : d > 0
                                                                            ? '$d ms'
                                                                            : timedOut
                                                                            ? tr(
                                                                                'delay timeout',
                                                                                '测速超时',
                                                                              )
                                                                            : tr(
                                                                                'Check',
                                                                                '测速',
                                                                              ),
                                                                        style: TextStyle(
                                                                          fontSize:
                                                                              12,
                                                                          color:
                                                                              d > 0
                                                                              ? (dark ? const Color(0xff14a014) : const Color(0xff41b883))
                                                                              : timedOut
                                                                              ? (dark ? const Color(0xffdb4b4b) : const Color(0xffec0505))
                                                                              : (dark ? Colors.white70 : const Color(0xff2c3e50)),
                                                                        ),
                                                                      ),
                                                                    ),
                                                                  );
                                                                },
                                                              ),
                                                            ],
                                                          ),
                                                        ),
                                                      ),
                                                    ),
                                                  ),
                                                ],
                                              ),
                                            ),
                                          ),
                                      ],
                                    ),
                                ],
                              ),
                        ],
                      ),
                    ),
                  Positioned(
                    bottom: 10,
                    right: 45,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        icon(
                          Icons.dns_outlined,
                          tr('Providers', '提供者'),
                          editProvider,
                        ),
                        if (settings['showProxyFilter'] != false) ...[
                          if (showProxySearch)
                            Container(
                              width: 150,
                              height: 30,
                              margin: const EdgeInsets.only(right: 6),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                              ),
                              decoration: BoxDecoration(
                                color: const Color(0xff494949),
                                borderRadius: BorderRadius.circular(5),
                              ),
                              alignment: Alignment.center,
                              child: TextField(
                                controller: proxySearch,
                                style: const TextStyle(
                                  fontSize: 13,
                                  color: Colors.white,
                                ),
                                onChanged: (v) =>
                                    repaint(() => proxyNeedle = v),
                                decoration: InputDecoration(
                                  isDense: true,
                                  border: InputBorder.none,
                                  hintText: tr('Filter', '筛选'),
                                  hintStyle: const TextStyle(
                                    color: Colors.white60,
                                  ),
                                  contentPadding: EdgeInsets.zero,
                                ),
                              ),
                            ),
                          Material(
                            color: const Color(0xff494949),
                            borderRadius: BorderRadius.circular(5),
                            child: InkWell(
                              borderRadius: BorderRadius.circular(5),
                              onTap: () => repaint(() {
                                showProxySearch = !showProxySearch;
                                if (!showProxySearch) {
                                  proxyNeedle = '';
                                  proxySearch.clear();
                                }
                              }),
                              child: Tooltip(
                                message: tr('Filter', '筛选'),
                                child: SizedBox(
                                  width: 30,
                                  height: 30,
                                  child: Icon(
                                    showProxySearch
                                        ? Icons.close
                                        : Icons.filter_list,
                                    size: 18,
                                    color: Colors.white,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  if ((settings['proxyMiniListWidth'] as num? ?? 100) > 0 &&
                      entries.length > 1)
                    CfwSectionNavigator(
                      labels: entries.map((g) => g.key).toList(),
                      expandedWidth:
                          (settings['proxyMiniListWidth'] as num? ?? 100)
                              .toDouble()
                              .clamp(60, 260),
                      activeIndex: topProxyGroupIndex,
                      onSelected: (i) => jump(entries[i].key, i),
                    ),
                ],
              );
            },
          ),
        ),
      ],
    );
  }
}

class _PreferenceInput extends StatefulWidget {
  const _PreferenceInput({
    super.key,
    required this.value,
    required this.label,
    required this.suffix,
    required this.onSaved,
  });
  final String value, label, suffix;
  final bool Function(String) onSaved;
  @override
  State<_PreferenceInput> createState() => _PreferenceInputState();
}

class _PreferenceInputState extends State<_PreferenceInput> {
  late final text = TextEditingController(text: widget.value);
  final focus = FocusNode();
  @override
  void initState() {
    super.initState();
    focus.addListener(commit);
  }

  void commit() {
    if (focus.hasFocus || text.text == widget.value) return;
    if (!widget.onSaved(text.text)) text.text = widget.value;
  }

  @override
  void didUpdateWidget(_PreferenceInput old) {
    super.didUpdateWidget(old);
    if (!focus.hasFocus && old.value != widget.value) text.text = widget.value;
  }

  @override
  void dispose() {
    focus.removeListener(commit);
    focus.dispose();
    text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Semantics(
    label: widget.label,
    child: SizedBox(
      height: 25,
      child: TextField(
        controller: text,
        focusNode: focus,
        textAlign: TextAlign.center,
        onSubmitted: (_) => focus.unfocus(),
        maxLines: 1,
        style: const TextStyle(
          fontSize: 13,
          height: 1.15,
          fontWeight: FontWeight.w400,
          letterSpacing: 0,
        ),
        decoration: InputDecoration(
          filled: true,
          fillColor: Theme.of(context).brightness == Brightness.dark
              ? const Color(0xff303035)
              : Colors.white,
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(2),
            borderSide: BorderSide.none,
          ),
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 8,
            vertical: 5,
          ),
          isDense: true,
          suffixText: widget.suffix.isEmpty ? null : widget.suffix,
        ),
      ),
    ),
  );
}
