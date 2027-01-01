import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../core/app_state.dart';
import '../core/models.dart';
import '../core/protocol.dart';
import '../i18n/strings.dart';
import '../theme/theme.dart';
import '../widgets/cm_widgets.dart';
import 'core_tools_dialogs.dart';

class ProxiesView extends StatefulWidget {
  const ProxiesView({super.key, required this.app});

  final AppState app;

  @override
  State<ProxiesView> createState() => _ProxiesViewState();
}

class _ProxiesViewState extends State<ProxiesView>
    with SingleTickerProviderStateMixin {
  final _searchCtrl = TextEditingController();
  final _groupSearchCtrl = TextEditingController();
  final _nodeSearchCtrl = TextEditingController();
  final _scrollCtrl = ScrollController();
  final _tabletScrollCtrl = ScrollController();
  final Map<String, GlobalKey> _groupAnchors = {};
  final Map<String, GlobalKey> _nodeAnchors = {};
  final ValueNotifier<int> _topGroupIndex = ValueNotifier<int>(0);
  String _tabletGroup = '';
  bool _tabletShowNodes = false;
  TabController? _cmfaTabCtrl;
  List<String> _cmfaTabKeys = const [];
  bool _cmfaTestingAll = false;

  @override
  void initState() {
    super.initState();
    _searchCtrl.text = widget.app.proxySearch;
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    _groupSearchCtrl.dispose();
    _nodeSearchCtrl.dispose();
    _scrollCtrl.dispose();
    _tabletScrollCtrl.dispose();
    _topGroupIndex.dispose();
    _cmfaTabCtrl?.dispose();
    super.dispose();
  }

  int _nodeLatency(String name) {
    final groups = widget.app.groups;
    final h = groups[name]?['history'] as List? ?? const [];
    if (h.isEmpty) return 0;
    final last = (h.last['delay'] as num?)?.toInt() ?? 0;
    if (widget.app.settings['proxyDelayType'] != 'mean') return last;
    final mean = h.last['meanDelay'] as num?;
    if (mean != null) return mean.round();
    if (h.length < 2 || last == 0) return last;
    final prev = (h[h.length - 2]['delay'] as num?)?.toInt() ?? 0;
    return prev == 0 ? last : ((prev + last) / 2).round();
  }

  List<String> _filteredMembers(MapEntry<String, dynamic> g, String filter) {
    final app = widget.app;
    final groups = app.groups;
    final list = List<String>.from(g.value['all'] as List).where((n) {
      if (filter.isNotEmpty &&
          !n.toLowerCase().contains(filter) &&
          !g.key.toLowerCase().contains(filter)) {
        return false;
      }
      if (app.hideTimeoutGroups.contains(g.key)) {
        final h = groups[n]?['history'] as List? ?? const [];
        if (h.isNotEmpty && ((h.last['delay'] as num?)?.toInt() ?? 0) == 0) {
          return false;
        }
      }
      return true;
    }).toList();

    switch (app.settings['proxyOrder']) {
      case 'latency':
        list.sort((a, b) {
          final la = _nodeLatency(a);
          final lb = _nodeLatency(b);
          return (la == 0 ? 999999 : la).compareTo(lb == 0 ? 999999 : lb);
        });
      case 'alphabet':
        list.sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
    }
    return list;
  }

  static const _locateAlignment = 0.25;

  void _jumpToGroup(String name) {
    // CMFA phone layout switches tabs directly.
    if (_cmfaTabCtrl != null) {
      final idx = _cmfaTabKeys.indexOf(name);
      if (idx >= 0 && idx < _cmfaTabCtrl!.length) {
        _cmfaTabCtrl!.animateTo(idx);
      }
      return;
    }
    // Tablet layout switches the active group and opens its node pane.
    if (widget.app.isAndroid) {
      setState(() {
        _tabletGroup = name;
        _tabletShowNodes = true;
      });
      return;
    }
    // expandGroup notifies, which schedules the frame the post-frame callback
    // relies on; removing the entry silently used to defer the jump until the
    // next poll tick.
    widget.app.expandGroup(name);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final ctx = _groupAnchors[name]?.currentContext;
      if (ctx != null) {
        Scrollable.ensureVisible(
          ctx,
          duration: const Duration(milliseconds: 160),
        );
      }
    });
  }

  void _locateSelected(String groupName, String selectedName, int cols) {
    if (selectedName.isEmpty) return;
    widget.app.expandGroup(groupName);
    final key = _nodeAnchors.putIfAbsent(
      '$groupName\n$selectedName',
      GlobalKey.new,
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final ctx = key.currentContext;
      if (ctx != null) {
        Scrollable.ensureVisible(
          ctx,
          alignment: _locateAlignment,
          duration: const Duration(milliseconds: 180),
        );
        return;
      }
      if (!_scrollCtrl.hasClients) return;
      // Tiles live in a lazily built SliverGrid: a tile farther than the
      // viewport cache extent has no element yet, so `ensureVisible` would be
      // a silent no-op. The group header is always built and rows have a fixed
      // pitch, so jump to the derived offset first and snap once it is built.
      final headerRo = _groupAnchors[groupName]?.currentContext
          ?.findRenderObject();
      final scrollableRo = _scrollCtrl.position.context.notificationContext
          ?.findRenderObject();
      if (headerRo is! RenderBox ||
          !headerRo.attached ||
          !headerRo.hasSize ||
          scrollableRo is! RenderBox) {
        return;
      }
      final group = _visibleGroups()
          .where((e) => e.key == groupName)
          .firstOrNull;
      if (group == null) return;
      final members = _filteredMembers(
        group,
        widget.app.proxySearch.trim().toLowerCase(),
      );
      final index = members.indexOf(selectedName);
      if (index < 0) return;
      const gridTopPadding = 8.0;
      final isCompact = widget.app.proxyDensity == 'compact';
      final rowPitch = (isCompact ? 46.0 : 58.0) + (isCompact ? 6.0 : 8.0);
      final headerTop =
          _scrollCtrl.offset +
          headerRo.localToGlobal(Offset.zero, ancestor: scrollableRo).dy;
      final tileTop =
          headerTop +
          headerRo.size.height +
          gridTopPadding +
          (index ~/ cols) * rowPitch;
      final position = _scrollCtrl.position;
      _scrollCtrl.jumpTo(
        (tileTop - position.viewportDimension * _locateAlignment).clamp(
          position.minScrollExtent,
          position.maxScrollExtent,
        ),
      );
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final revealed = key.currentContext;
        if (revealed != null) {
          Scrollable.ensureVisible(
            revealed,
            alignment: _locateAlignment,
            duration: const Duration(milliseconds: 180),
          );
        }
      });
    });
  }

  Future<void> _openNodeContextMenu(
    BuildContext context,
    String nodeName,
    List<MapEntry<String, dynamic>> entries,
    Offset? pos,
  ) async {
    final s = S(widget.app.zh);
    final hasGroup = entries.any((e) => e.key == nodeName);
    String? picked;
    if (pos != null && !widget.app.isAndroid) {
      final overlay =
          Overlay.of(context).context.findRenderObject() as RenderBox?;
      if (overlay == null) return;
      picked = await showMenu<String>(
        context: context,
        position: RelativeRect.fromRect(
          Rect.fromLTWH(pos.dx, pos.dy, 1, 1),
          Offset.zero & overlay.size,
        ),
        items: [
          if (hasGroup)
            PopupMenuItem(
              value: 'group',
              child: Text(s.t('Go to group', '转到代理组')),
            ),
          PopupMenuItem(
            value: 'connections',
            child: Text(s.t('Show connections', '显示连接')),
          ),
          PopupMenuItem(
            value: 'action',
            child: Text(s.t('Run script', '运行脚本')),
          ),
        ],
      );
    } else {
      picked = await showModalBottomSheet<String>(
        context: context,
        builder: (ctx) => SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (hasGroup)
                ListTile(
                  leading: const Icon(Icons.subdirectory_arrow_right),
                  title: Text(s.t('Go to group', '转到代理组')),
                  onTap: () => Navigator.pop(ctx, 'group'),
                ),
              ListTile(
                leading: const Icon(Icons.cable),
                title: Text(s.t('Show connections', '显示连接')),
                onTap: () => Navigator.pop(ctx, 'connections'),
              ),
              ListTile(
                leading: const Icon(Icons.code),
                title: Text(s.t('Run script', '运行脚本')),
                onTap: () => Navigator.pop(ctx, 'action'),
              ),
            ],
          ),
        ),
      );
    }

    if (picked == 'group') {
      _jumpToGroup(nodeName);
    } else if (picked == 'connections') {
      widget.app.setConnectionSearch(nodeName);
      await widget.app.selectPage(AppPage.connections);
    } else if (picked == 'action') {
      await widget.app.operate(
        () => widget.app.core.runAction(key: 'proxy', name: nodeName),
      );
    }
  }

  Future<void> _openProvidersEditor(BuildContext context) async {
    final s = S(widget.app.zh);
    try {
      final res = await widget.app.core.providers();
      final providers = Map<String, dynamic>.from(
        res['providers'] as Map? ?? const {},
      );
      if (!context.mounted) return;
      final selected = await showDialog<String>(
        context: context,
        builder: (c) => SimpleDialog(
          title: Text(s.t('Providers', '提供者')),
          children: [
            if (providers.isEmpty)
              Padding(
                padding: const EdgeInsets.all(16),
                child: Text(s.t('No providers', '暂无提供者')),
              ),
            for (final name in providers.keys)
              SimpleDialogOption(
                onPressed: () => Navigator.pop(c, name),
                child: Text(name),
              ),
          ],
        ),
      );
      if (selected == null || !context.mounted) return;
      final old = await widget.app.core.providerRead(name: selected);
      if (!context.mounted) return;
      final updated = await editDocumentContent(
        context,
        widget.app,
        title: selected,
        content: old,
        ext: 'yaml',
        internalOnly: widget.app.settings['editProfileWithCFWEditor'] == true,
      );
      if (updated != null) {
        await widget.app.operate(
          () => widget.app.core.providerWrite(name: selected, text: updated),
        );
      }
    } catch (e) {
      widget.app.notify(e.toString());
    }
  }

  List<MapEntry<String, dynamic>> _visibleGroups() {
    final app = widget.app;
    final groups = app.groups;
    final mode = (app.settings['mode'] ?? 'rule').toString();
    final globalOrder = (groups['GLOBAL']?['all'] as List? ?? const [])
        .map((e) => e.toString())
        .toList();
    final orderedKeys = <String>[
      for (final k in globalOrder)
        if (groups.containsKey(k)) k,
      for (final k in groups.keys)
        if (!globalOrder.contains(k)) k,
    ];
    return orderedKeys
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
              (app.settings['hideUnselectableGroup'] != true ||
                  e.value['type'] == 'Selector'),
        )
        .toList();
  }

  @override
  Widget build(BuildContext context) {
    final app = widget.app;
    final s = S(app.zh);
    final tokens = CmTokens.of(context);
    final mode = (app.settings['mode'] ?? 'rule').toString();
    final groups = app.groups;
    final entries = _visibleGroups();
    if (app.isAndroid && MediaQuery.sizeOf(context).shortestSide >= 600) {
      return _buildTablet(context, entries, mode);
    }

    final filter = app.proxySearch.trim().toLowerCase();

    // Android phones render the Clash Meta for Android layout: one tab per
    // group, a flash-test FAB, and mode/sort in the overflow menu.
    if (app.isAndroid) {
      return _buildCmfa(context, entries, mode, filter);
    }

    return LayoutBuilder(
      builder: (ctx, box) {
        final compact = box.maxWidth < CmTheme.mobileBreakpoint;
        final hPad = compact ? 14.0 : 20.0;
        final isCompactDensity = app.proxyDensity == 'compact';
        final rawTileWidth = (app.settings['proxyItemWidth'] as num? ?? 260)
            .toDouble();
        final desiredTileWidth = isCompactDensity
            ? rawTileWidth.clamp(150.0, 195.0)
            : rawTileWidth.clamp(250.0, 420.0);
        final tileHeight = isCompactDensity ? 46.0 : 58.0;
        final tileGap = isCompactDensity ? 6.0 : 8.0;
        final gridWidth = (box.maxWidth - hPad * 2 - 24).clamp(240.0, 2000.0);
        final cols = compact
            ? (box.maxWidth >= 392 ? 2 : 1)
            : (gridWidth / desiredTileWidth).floor().clamp(1, 8);

        return Column(
          children: [
            CmPageHeader(
              horizontalPadding: hPad,
              height: compact ? 104 : CmTheme.pageHeaderHeight,
              child: compact
                  ? Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: CmSegmentedSelect<String>(
                                value: mode,
                                items: const ['global', 'rule', 'direct'],
                                label: s.optionLabel,
                                onChanged: app.busy
                                    ? null
                                    : (v) => app.setSetting('mode', v),
                              ),
                            ),
                            const SizedBox(width: 8),
                            CmActionButton(
                              label: s.optionLabel('script'),
                              compact: true,
                              onPressed: () => showScriptTestDialog(ctx, app),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        Row(
                          children: [
                            Expanded(
                              child: CmSearchField(
                                controller: _searchCtrl,
                                hint: s.t('Filter nodes or groups', '筛选节点或分组'),
                                onChanged: app.setProxySearch,
                              ),
                            ),
                            const SizedBox(width: 6),
                            IconButton(
                              tooltip: s.t('Providers', '提供者'),
                              onPressed: () => _openProvidersEditor(ctx),
                              icon: Icon(
                                Icons.dns_outlined,
                                size: 19,
                                color: tokens.inkMuted,
                              ),
                            ),
                          ],
                        ),
                      ],
                    )
                  : Row(
                      children: [
                        Flexible(
                          child: CmSegmentedSelect<String>(
                            value: mode,
                            items: const ['global', 'rule', 'direct'],
                            label: s.optionLabel,
                            onChanged: app.busy
                                ? null
                                : (v) => app.setSetting('mode', v),
                          ),
                        ),
                        const SizedBox(width: 8),
                        // Script test is ClashModern-specific, so it stays
                        // one quiet icon away from the original three modes.
                        IconButton(
                          tooltip: s.t('Run script', '运行脚本'),
                          onPressed: app.busy
                              ? null
                              : () => showScriptTestDialog(ctx, app),
                          icon: Icon(
                            Icons.play_arrow,
                            size: 20,
                            color: tokens.inkMuted,
                          ),
                        ),
                        if (app.settings['showProxyFilter'] != false) ...[
                          const SizedBox(width: 8),
                          Expanded(
                            child: CmSearchField(
                              controller: _searchCtrl,
                              hint: s.t('Search nodes', '筛选节点'),
                              onChanged: app.setProxySearch,
                            ),
                          ),
                        ] else
                          const Spacer(),
                        const SizedBox(width: 8),
                        IconButton(
                          tooltip: s.t('Sort by latency', '按延迟排序'),
                          onPressed: () {
                            final cur = (app.settings['proxyOrder'] ?? 'default')
                                .toString();
                            final next = cur == 'latency'
                                ? 'default'
                                : 'latency';
                            unawaited(app.setSetting('proxyOrder', next));
                          },
                          icon: Icon(
                            Icons.sort,
                            size: 19,
                            color: app.settings['proxyOrder'] == 'latency'
                                ? tokens.accentSignal
                                : tokens.inkMuted,
                          ),
                        ),
                        IconButton(
                          tooltip: s.t('Test all groups', '全部测速'),
                          onPressed: app.busy || entries.isEmpty
                              ? null
                              : () => unawaited(_testAllGroups(entries)),
                          icon: Icon(
                            Icons.bolt,
                            size: 19,
                            color: tokens.accentSignal,
                          ),
                        ),
                        IconButton(
                          key: const ValueKey('proxy-density-toggle'),
                          tooltip: isCompactDensity
                              ? s.t('Comfortable grid', '舒适网格')
                              : s.t('Compact grid', '紧凑网格'),
                          onPressed: () => app.setProxyDensity(
                            isCompactDensity ? 'comfortable' : 'compact',
                          ),
                          icon: Icon(
                            isCompactDensity
                                ? Icons.view_comfy_alt_outlined
                                : Icons.view_agenda_outlined,
                            size: 19,
                            color: tokens.inkMuted,
                          ),
                        ),
                        CmActionButton(
                          label: s.t('Providers', '提供者'),
                          compact: true,
                          icon: Icons.dns_outlined,
                          onPressed: () => _openProvidersEditor(ctx),
                        ),
                      ],
                    ),
            ),
            Expanded(
              child: mode == 'direct'
                  ? CmEmptyState(
                      icon: Icons.compare_arrows,
                      title: s.t('Direct mode active', '当前处于直连模式'),
                      subtitle: s.t(
                        'Traffic bypasses proxy groups. Switch to Rule or Global mode to route through proxies.',
                        '所有流量将直连出站。切换至规则或全局模式以使用代理组。',
                      ),
                      actionLabel: s.t('Switch to Rule mode', '切换至规则模式'),
                      onAction: () => app.setSetting('mode', 'rule'),
                    )
                  : entries.isEmpty
                  ? CmEmptyState(
                      icon: Icons.hub_outlined,
                      title: s.t(
                        'No proxy groups in active profile',
                        '当前配置中没有代理组',
                      ),
                      subtitle: s.t(
                        'Import or select a profile with proxy groups to get started.',
                        '前往配置页导入或切换包含代理组的配置文件。',
                      ),
                      actionLabel: s.t('Go to Profiles', '前往配置页'),
                      onAction: () => app.selectPage(AppPage.profiles),
                    )
                  : Stack(
                      children: [
                        NotificationListener<ScrollNotification>(
                          onNotification: (_) {
                            _updateTopGroup(entries);
                            return false;
                          },
                          child: CustomScrollView(
                            controller: _scrollCtrl,
                            slivers: [
                              SliverPadding(
                                padding: EdgeInsets.fromLTRB(
                                  hPad,
                                  12,
                                  compact ? hPad : hPad + 24,
                                  28,
                                ),
                                sliver: SliverMainAxisGroup(
                                  slivers: [
                                    for (final g in entries) ...[
                                      () {
                                        final members = _filteredMembers(
                                          g,
                                          filter,
                                        );
                                        if (members.isEmpty &&
                                            filter.isNotEmpty) {
                                          return const SliverToBoxAdapter(
                                            child: SizedBox.shrink(),
                                          );
                                        }
                                        final selectedNode =
                                            (g.value['now'] ?? '').toString();
                                        return SliverMainAxisGroup(
                                          slivers: [
                                            SliverToBoxAdapter(
                                              child: _GroupHeader(
                                                key: _groupAnchors.putIfAbsent(
                                                  g.key,
                                                  GlobalKey.new,
                                                ),
                                                groupName: g.key,
                                                groupData:
                                                    Map<String, dynamic>.from(
                                                      g.value as Map,
                                                    ),
                                                collapsed: app.collapsedGroups
                                                    .contains(g.key),
                                                hideTimedOut: app
                                                    .hideTimeoutGroups
                                                    .contains(g.key),
                                                sortedByLatency:
                                                    app.settings['proxyOrder'] ==
                                                    'latency',
                                                canCollapse: mode != 'global',
                                                s: s,
                                                onToggleCollapse: () =>
                                                    app.toggleGroupCollapsed(
                                                      g.key,
                                                    ),
                                                onToggleSortLatency: () {
                                                  final cur =
                                                      (app.settings['proxyOrder'] ??
                                                              'default')
                                                          .toString();
                                                  unawaited(
                                                    app.setSetting(
                                                      'proxyOrder',
                                                      cur == 'latency'
                                                          ? 'default'
                                                          : 'latency',
                                                    ),
                                                  );
                                                },
                                                onLocateSelected: () =>
                                                    _locateSelected(
                                                      g.key,
                                                      selectedNode,
                                                      cols,
                                                    ),
                                                onToggleHideTimedOut: () => app
                                                    .toggleHideTimedOut(g.key),
                                                onTestGroup: () =>
                                                    app.testGroupDelay(
                                                      g.key,
                                                      List<String>.from(
                                                        g.value['all'] as List,
                                                      ),
                                                    ),
                                              ),
                                            ),
                                            if (!app.collapsedGroups.contains(
                                              g.key,
                                            ))
                                              SliverPadding(
                                                padding: const EdgeInsets.only(
                                                  top: 8,
                                                  bottom: 16,
                                                ),
                                                sliver: SliverGrid(
                                                  delegate: SliverChildBuilderDelegate((
                                                    ctx,
                                                    i,
                                                  ) {
                                                    final nodeName = members[i];
                                                    final pInfo =
                                                        Map<
                                                          String,
                                                          dynamic
                                                        >.from(
                                                          groups[nodeName]
                                                                  as Map? ??
                                                              const {},
                                                        );
                                                    final latency =
                                                        _nodeLatency(nodeName);
                                                    final hist =
                                                        pInfo['history']
                                                            as List? ??
                                                        const [];
                                                    final timedOut =
                                                        hist.isNotEmpty &&
                                                        latency == 0;
                                                    final isSelected =
                                                        selectedNode ==
                                                        nodeName;
                                                    return _ProxyTile(
                                                      key: isSelected
                                                          ? _nodeAnchors
                                                                .putIfAbsent(
                                                                  '${g.key}\n$nodeName',
                                                                  GlobalKey.new,
                                                                )
                                                          : ValueKey(
                                                              '${g.key}\n$nodeName',
                                                            ),
                                                      name: nodeName,
                                                      info: pInfo,
                                                      selected: isSelected,
                                                      selectable:
                                                          g.value['type'] ==
                                                          'Selector',
                                                      testing: app.testingNodes
                                                          .contains(nodeName),
                                                      latency: latency,
                                                      timedOut: timedOut,
                                                      s: s,
                                                      onSelect: () =>
                                                          app.selectProxy(
                                                            g.key,
                                                            nodeName,
                                                          ),
                                                      onTest: () =>
                                                          app.testNodeDelay(
                                                            nodeName,
                                                          ),
                                                      onSecondaryTap: (pos) =>
                                                          _openNodeContextMenu(
                                                            ctx,
                                                            nodeName,
                                                            entries,
                                                            pos,
                                                          ),
                                                      onLongPress: () =>
                                                          _openNodeContextMenu(
                                                            ctx,
                                                            nodeName,
                                                            entries,
                                                            null,
                                                          ),
                                                    );
                                                  }, childCount: members.length),
                                                  gridDelegate:
                                                      SliverGridDelegateWithFixedCrossAxisCount(
                                                        crossAxisCount: cols,
                                                        crossAxisSpacing:
                                                            tileGap,
                                                        mainAxisSpacing:
                                                            tileGap,
                                                        mainAxisExtent:
                                                            tileHeight,
                                                      ),
                                                ),
                                              ),
                                          ],
                                        );
                                      }(),
                                    ],
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                        if (!compact &&
                            (app.settings['proxyMiniListWidth'] as num? ??
                                    100) >
                                0 &&
                            entries.length > 1)
                          ValueListenableBuilder<int>(
                            valueListenable: _topGroupIndex,
                            builder: (_, topIndex, _) => CmSectionNavigator(
                              labels: entries.map((e) => e.key).toList(),
                              expandedWidth:
                                  (app.settings['proxyMiniListWidth'] as num? ??
                                          100)
                                      .toDouble()
                                      .clamp(70, 240),
                              activeIndex: topIndex,
                              onSelected: (i) => _jumpToGroup(entries[i].key),
                            ),
                          ),
                      ],
                    ),
            ),
          ],
        );
      },
    );
  }

  /// Clash Meta for Android layout: one tab per group, a flash-test FAB, and
  /// mode/sort/providers in the overflow menu.
  Widget _buildCmfa(
    BuildContext context,
    List<MapEntry<String, dynamic>> entries,
    String mode,
    String filter,
  ) {
    final app = widget.app;
    final s = S(app.zh);
    final tokens = CmTokens.of(context);
    final groups = entries
        .where((g) => filter.isEmpty || _filteredMembers(g, filter).isNotEmpty)
        .toList();

    // Keep the tab controller in sync with the visible group set while
    // preserving the previously selected group when possible.
    final keys = groups.map((g) => g.key).toList();
    if (keys.join('\n') != _cmfaTabKeys.join('\n')) {
      final prevKey =
          (_cmfaTabCtrl != null &&
              _cmfaTabCtrl!.index >= 0 &&
              _cmfaTabCtrl!.index < _cmfaTabKeys.length)
          ? _cmfaTabKeys[_cmfaTabCtrl!.index]
          : null;
      final oldCtrl = _cmfaTabCtrl;
      final nextIndex = prevKey == null ? 0 : keys.indexOf(prevKey);
      _cmfaTabKeys = keys;
      _cmfaTabCtrl = keys.isEmpty
          ? null
          : TabController(
              length: keys.length,
              initialIndex: nextIndex >= 0 ? nextIndex : 0,
              vsync: this,
            );
      if (oldCtrl != null) {
        WidgetsBinding.instance.addPostFrameCallback((_) => oldCtrl.dispose());
      }
    }

    return Scaffold(
      backgroundColor: tokens.bgCanvas,
      floatingActionButton: FloatingActionButton(
        key: const ValueKey('cmfa-url-test'),
        tooltip: s.t('Test latency', '测试延迟'),
        onPressed: app.busy ? null : () => unawaited(_testAllGroups(entries)),
        child: _cmfaTestingAll
            ? const SizedBox(
                width: 20,
                height: 20,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            : const Icon(Icons.bolt),
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 8, 14, 0),
            child: Row(
              children: [
                Expanded(
                  child: CmSearchField(
                    controller: _searchCtrl,
                    hint: s.t('Filter nodes or groups', '筛选节点或分组'),
                    onChanged: app.setProxySearch,
                  ),
                ),
                const SizedBox(width: 6),
                MenuAnchor(
                  style: MenuStyle(
                    backgroundColor: WidgetStatePropertyAll(tokens.bgSurface),
                  ),
                  menuChildren: [
                    SubmenuButton(
                      menuChildren: [
                        for (final m in const ['rule', 'global', 'direct'])
                          MenuItemButton(
                            onPressed: app.busy
                                ? null
                                : () => app.setSetting('mode', m),
                            child: Text(
                              (mode == m ? '✓ ' : '') + s.optionLabel(m),
                            ),
                          ),
                      ],
                      child: Text(s.t('Mode', '模式')),
                    ),
                    SubmenuButton(
                      menuChildren: [
                        for (final o in const [
                          'default',
                          'alphabet',
                          'latency',
                        ])
                          MenuItemButton(
                            onPressed: () => app.setSetting('proxyOrder', o),
                            child: Text(
                              (app.settings['proxyOrder'] == o ? '✓ ' : '') +
                                  _sortLabel(s, o),
                            ),
                          ),
                      ],
                      child: Text(s.t('Sort', '排序')),
                    ),
                    MenuItemButton(
                      onPressed: () => _openProvidersEditor(context),
                      child: Text(s.t('Providers', '提供者')),
                    ),
                  ],
                  builder: (_, controller, _) => IconButton(
                    tooltip: s.t('More', '更多'),
                    onPressed: () => controller.isOpen
                        ? controller.close()
                        : controller.open(),
                    icon: Icon(
                      Icons.more_vert,
                      size: 20,
                      color: tokens.inkMuted,
                    ),
                  ),
                ),
              ],
            ),
          ),
          if (groups.isEmpty)
            Expanded(
              child: mode == 'direct'
                  ? CmEmptyState(
                      icon: Icons.compare_arrows,
                      title: s.t('Direct mode active', '当前处于直连模式'),
                      subtitle: s.t(
                        'Traffic bypasses proxy groups. Switch to Rule or Global mode to route through proxies.',
                        '所有流量将直连出站。切换至规则或全局模式以使用代理组。',
                      ),
                      actionLabel: s.t('Switch to Rule mode', '切换至规则模式'),
                      onAction: () => app.setSetting('mode', 'rule'),
                    )
                  : CmEmptyState(
                      icon: Icons.hub_outlined,
                      title: s.t(
                        'No proxy groups in active profile',
                        '当前配置中没有代理组',
                      ),
                      subtitle: s.t(
                        'Import or select a profile with proxy groups to get started.',
                        '前往配置页导入或切换包含代理组的配置文件。',
                      ),
                      actionLabel: s.t('Go to Profiles', '前往配置页'),
                      onAction: () => app.selectPage(AppPage.profiles),
                    ),
            )
          else ...[
            TabBar(
              key: const ValueKey('cmfa-group-tabs'),
              controller: _cmfaTabCtrl,
              isScrollable: true,
              tabAlignment: TabAlignment.start,
              labelColor: tokens.inkPrimary,
              unselectedLabelColor: tokens.inkMuted,
              indicatorColor: tokens.accentSignal,
              dividerColor: tokens.divider,
              tabs: [for (final g in groups) Tab(text: g.key)],
            ),
            Expanded(
              child: TabBarView(
                controller: _cmfaTabCtrl,
                children: [
                  for (final g in groups) _cmfaGroupPage(context, g, filter),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _cmfaGroupPage(
    BuildContext context,
    MapEntry<String, dynamic> g,
    String filter,
  ) {
    final app = widget.app;
    final s = S(app.zh);
    final members = _filteredMembers(g, filter);
    final bottomInset = cmMobileScrollBottom(context, 96);
    // Small phones at large text scales need one wide tile instead of two
    // cramped ones, and a taller row so the metadata line still fits.
    final width = MediaQuery.sizeOf(context).width;
    final textScale = MediaQuery.textScalerOf(context).scale(1.0);
    // 390dp phones need a single column; 2.0 text scale needs extra horizontal room.
    final twoColumns = width >= 392 && textScale <= 1.35;
    return GridView.builder(
      padding: EdgeInsets.fromLTRB(14, 12, 14, bottomInset),
      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: twoColumns ? 2 : 1,
        crossAxisSpacing: 8,
        mainAxisSpacing: 8,
        mainAxisExtent: 54 * textScale,
      ),
      itemCount: members.length,
      itemBuilder: (ctx, i) {
        final nodeName = members[i];
        final pInfo = Map<String, dynamic>.from(
          app.groups[nodeName] as Map? ?? const {},
        );
        final latency = _nodeLatency(nodeName);
        final hist = pInfo['history'] as List? ?? const [];
        final timedOut = hist.isNotEmpty && latency == 0;
        return _ProxyTile(
          key: ValueKey('${g.key}\n$nodeName'),
          name: nodeName,
          info: pInfo,
          selected: g.value['now'] == nodeName,
          selectable: g.value['type'] == 'Selector',
          testing: app.testingNodes.contains(nodeName),
          latency: latency,
          timedOut: timedOut,
          s: s,
          onSelect: () => app.selectProxy(g.key, nodeName),
          onTest: () => app.testNodeDelay(nodeName),
          onSecondaryTap: (_) {},
          onLongPress: () =>
              _openNodeContextMenu(context, nodeName, _visibleGroups(), null),
        );
      },
    );
  }

  Future<void> _testAllGroups(List<MapEntry<String, dynamic>> entries) async {
    if (_cmfaTestingAll) return;
    setState(() => _cmfaTestingAll = true);
    try {
      for (final g in entries) {
        await widget.app.testGroupDelay(
          g.key,
          List<String>.from(g.value['all'] as List),
        );
      }
    } finally {
      if (mounted) setState(() => _cmfaTestingAll = false);
    }
  }

  String _sortLabel(S s, String option) {
    switch (option) {
      case 'alphabet':
        return s.t('Alphabet', '按名称');
      case 'latency':
        return s.t('Latency', '按延迟');
      default:
        return s.t('Default', '默认');
    }
  }

  Widget _buildTablet(
    BuildContext context,
    List<MapEntry<String, dynamic>> entries,
    String mode,
  ) {
    final app = widget.app;
    final s = S(app.zh);
    final tokens = CmTokens.of(context);
    if (_tabletGroup.isEmpty || !entries.any((e) => e.key == _tabletGroup)) {
      final firstSelector = entries
          .where((e) => e.value['type'] == 'Selector')
          .firstOrNull;
      _tabletGroup = (firstSelector ?? entries.firstOrNull)?.key ?? '';
    }
    final active = entries.where((e) => e.key == _tabletGroup).firstOrNull;
    final groupFilter = _groupSearchCtrl.text.trim().toLowerCase();
    final shownGroups = entries
        .where((e) => e.key.toLowerCase().contains(groupFilter))
        .toList();

    Widget modeBar() => CmPageHeader(
      horizontalPadding: 16,
      height: 64,
      child: Row(
        children: [
          Expanded(
            child: CmSegmentedSelect<String>(
              value: mode,
              items: const ['global', 'rule', 'direct'],
              label: s.optionLabel,
              height: 44,
              onChanged: app.busy ? null : (v) => app.setSetting('mode', v),
            ),
          ),
          const SizedBox(width: 8),
          CmActionButton(
            label: s.optionLabel('script'),
            compact: true,
            icon: Icons.play_arrow,
            onPressed: () => showScriptTestDialog(context, app),
          ),
        ],
      ),
    );

    if (entries.isEmpty) {
      return Column(
        children: [
          modeBar(),
          Expanded(
            child: mode == 'direct'
                ? CmEmptyState(
                    icon: Icons.compare_arrows,
                    title: s.t('Direct mode active', '当前处于直连模式'),
                    subtitle: s.t(
                      'Traffic bypasses proxy groups. Switch to Rule or Global mode to route through proxies.',
                      '所有流量将直连出站。切换至规则或全局模式以使用代理组。',
                    ),
                    actionLabel: s.t('Switch to Rule mode', '切换至规则模式'),
                    onAction: () => app.setSetting('mode', 'rule'),
                  )
                : CmEmptyState(
                    icon: Icons.hub_outlined,
                    title: s.t(
                      'No proxy groups in active profile',
                      '当前配置中没有代理组',
                    ),
                    subtitle: s.t(
                      'Import or select a profile with proxy groups to get started.',
                      '前往配置页导入或切换包含代理组的配置文件。',
                    ),
                    actionLabel: s.t('Go to Profiles', '前往配置页'),
                    onAction: () => app.selectPage(AppPage.profiles),
                  ),
          ),
        ],
      );
    }

    Widget profileSelector() => Container(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 8),
      decoration: BoxDecoration(
        color: tokens.bgSurface,
        border: Border(bottom: BorderSide(color: tokens.border)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            s.t('Active profile', '当前配置'),
            style: TextStyle(fontSize: 11, color: tokens.inkMuted),
          ),
          const SizedBox(height: 4),
          DropdownButton<String>(
            value:
                app.files.any(
                  (file) =>
                      (file['time'] ?? '').toString() == app.activeProfileId,
                )
                ? app.activeProfileId
                : null,
            isExpanded: true,
            underline: const SizedBox.shrink(),
            isDense: true,
            items: [
              for (final file in app.files)
                DropdownMenuItem(
                  value: (file['time'] ?? '').toString(),
                  child: Text(
                    (file['name'] ?? file['time'] ?? '').toString(),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
            ],
            selectedItemBuilder: (context) => [
              for (final file in app.files)
                Text(
                  (file['name'] ?? file['time'] ?? '').toString(),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
            ],
            onChanged: app.busy || app.files.isEmpty
                ? null
                : (id) {
                    if (id != null && id != app.activeProfileId) {
                      unawaited(app.selectProfile(id));
                    }
                  },
          ),
        ],
      ),
    );

    Widget groupPane() => Column(
      children: [
        profileSelector(),
        Padding(
          padding: const EdgeInsets.all(10),
          child: CmSearchField(
            controller: _groupSearchCtrl,
            hint: s.t('Search groups', '搜索策略组'),
            onChanged: (_) => setState(() {}),
          ),
        ),
        Expanded(
          child: ListView.builder(
            padding: const EdgeInsets.fromLTRB(8, 0, 8, 12),
            itemCount: shownGroups.length,
            itemBuilder: (context, index) {
              final group = shownGroups[index];
              final selected = group.key == _tabletGroup;
              final data = Map<String, dynamic>.from(group.value as Map);
              return Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Material(
                  color: selected ? tokens.bgSurface : Colors.transparent,
                  borderRadius: BorderRadius.circular(12),
                  clipBehavior: Clip.antiAlias,
                  child: Container(
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                        color: selected
                            ? tokens.accentSignal
                            : Colors.transparent,
                      ),
                    ),
                    child: ListTile(
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 4,
                      ),
                      minTileHeight: 62,
                      selected: selected,
                      title: Text(
                        group.key,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      subtitle: Text(
                        '${data['type'] ?? ''} · ${(data['all'] as List).length} · ${data['now'] ?? ''}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      trailing: selected
                          ? Icon(
                              Icons.chevron_right,
                              color: tokens.accentSignal,
                            )
                          : null,
                      onTap: () => setState(() {
                        _tabletGroup = group.key;
                        _tabletShowNodes = true;
                        _nodeSearchCtrl.clear();
                      }),
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );

    Widget nodePane(bool landscape) {
      final groupData = Map<String, dynamic>.from(active!.value as Map);
      final nodeFilter = _nodeSearchCtrl.text.trim().toLowerCase();
      final members = _filteredMembers(active, nodeFilter);
      return Column(
        children: [
          Container(
            padding: const EdgeInsets.fromLTRB(14, 10, 14, 8),
            decoration: BoxDecoration(
              color: tokens.bgSurface,
              border: Border(bottom: BorderSide(color: tokens.border)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    if (!landscape)
                      IconButton(
                        tooltip: s.t('Back', '返回'),
                        onPressed: () =>
                            setState(() => _tabletShowNodes = false),
                        icon: const Icon(Icons.arrow_back),
                      )
                    else
                      Icon(
                        Icons.hub_outlined,
                        size: 20,
                        color: tokens.accentSignal,
                      ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        active.key,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    CmPillBadge(
                      label: (groupData['type'] ?? '').toString(),
                      color: tokens.accentSignal,
                    ),
                  ],
                ),
                const SizedBox(height: 2),
                Text(
                  '${s.t('Current', '当前')}: ${groupData['now'] ?? ''}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 12, color: tokens.inkMuted),
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: CmSearchField(
                        controller: _nodeSearchCtrl,
                        hint: s.t('Search nodes', '搜索节点'),
                        onChanged: (_) => setState(() {}),
                      ),
                    ),
                    const SizedBox(width: 6),
                    IconButton(
                      tooltip: s.t('Test latency', '测试延迟'),
                      onPressed: () => app.testGroupDelay(
                        active.key,
                        List<String>.from(groupData['all'] as List),
                      ),
                      icon: Icon(Icons.speed, color: tokens.accentSignal),
                    ),
                    IconButton(
                      tooltip: s.t('Show/Hide timed-out proxies', '显示或隐藏超时节点'),
                      onPressed: () => app.toggleHideTimedOut(active.key),
                      icon: Icon(
                        app.hideTimeoutGroups.contains(active.key)
                            ? Icons.visibility_off
                            : Icons.filter_alt_outlined,
                        color: tokens.inkMuted,
                      ),
                    ),
                    IconButton(
                      tooltip: s.t('Scroll to selected proxy', '定位到所选代理'),
                      onPressed: () {
                        final target = (groupData['now'] ?? '').toString();
                        final i = members.indexOf(target);
                        if (i >= 0 && _tabletScrollCtrl.hasClients) {
                          _tabletScrollCtrl.animateTo(
                            (i * 66).toDouble().clamp(
                              0,
                              _tabletScrollCtrl.position.maxScrollExtent,
                            ),
                            duration: const Duration(milliseconds: 180),
                            curve: Curves.easeOut,
                          );
                        }
                      },
                      icon: Icon(Icons.my_location, color: tokens.inkMuted),
                    ),
                  ],
                ),
              ],
            ),
          ),
          Expanded(
            child: members.isEmpty
                ? CmEmptyState(
                    icon: Icons.search_off,
                    title: s.t('No matching nodes', '没有匹配的节点'),
                    subtitle: s.t(
                      'Try a different search or show timed-out nodes.',
                      '请更换搜索词或显示超时节点。',
                    ),
                  )
                : ListView.builder(
                    controller: _tabletScrollCtrl,
                    padding: const EdgeInsets.fromLTRB(12, 8, 12, 20),
                    itemCount: members.length,
                    itemBuilder: (context, index) {
                      final name = members[index];
                      final info = Map<String, dynamic>.from(
                        app.groups[name] as Map? ?? const {},
                      );
                      final latency = _nodeLatency(name);
                      final history = info['history'] as List? ?? const [];
                      return Padding(
                        padding: const EdgeInsets.only(bottom: 6),
                        child: SizedBox(
                          height: 60,
                          child: _ProxyTile(
                            name: name,
                            info: info,
                            selected: groupData['now'] == name,
                            selectable: groupData['type'] == 'Selector',
                            testing: app.testingNodes.contains(name),
                            latency: latency,
                            timedOut: history.isNotEmpty && latency == 0,
                            s: s,
                            onSelect: () => app.selectProxy(active.key, name),
                            onTest: () => app.testNodeDelay(name),
                            onSecondaryTap: (pos) => _openNodeContextMenu(
                              context,
                              name,
                              entries,
                              pos,
                            ),
                            onLongPress: () => _openNodeContextMenu(
                              context,
                              name,
                              entries,
                              null,
                            ),
                          ),
                        ),
                      );
                    },
                  ),
          ),
        ],
      );
    }

    return LayoutBuilder(
      builder: (context, box) {
        final landscape = box.maxWidth > box.maxHeight;
        final body = landscape
            ? Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SizedBox(
                    width: (box.maxWidth * 0.30).clamp(260.0, 320.0),
                    child: groupPane(),
                  ),
                  Container(width: 1, color: tokens.border),
                  Expanded(child: nodePane(true)),
                ],
              )
            : _tabletShowNodes
            ? nodePane(false)
            : Column(
                children: [
                  modeBar(),
                  Expanded(child: groupPane()),
                ],
              );
        return PopScope(
          canPop: false,
          onPopInvokedWithResult: (didPop, _) {
            if (didPop) return;
            if (!landscape && _tabletShowNodes) {
              setState(() => _tabletShowNodes = false);
            } else {
              unawaited(app.vpn.moveTaskToBack());
            }
          },
          child: Scaffold(backgroundColor: tokens.bgCanvas, body: body),
        );
      },
    );
  }

  void _updateTopGroup(List<MapEntry<String, dynamic>> entries) {
    var best = 0;
    for (var i = 0; i < entries.length; i++) {
      final ctx = _groupAnchors[entries[i].key]?.currentContext;
      final ro = ctx?.findRenderObject();
      if (ro is RenderBox && ro.attached) {
        if (ro.localToGlobal(Offset.zero).dy <= 140) best = i;
      }
    }
    if (best != _topGroupIndex.value && mounted) {
      _topGroupIndex.value = best;
    }
  }
}

class _GroupHeader extends StatelessWidget {
  const _GroupHeader({
    super.key,
    required this.groupName,
    required this.groupData,
    required this.collapsed,
    required this.hideTimedOut,
    required this.sortedByLatency,
    required this.canCollapse,
    required this.s,
    required this.onToggleCollapse,
    required this.onToggleSortLatency,
    required this.onLocateSelected,
    required this.onToggleHideTimedOut,
    required this.onTestGroup,
  });

  final String groupName;
  final Json groupData;
  final bool collapsed;
  final bool hideTimedOut;
  final bool sortedByLatency;
  final bool canCollapse;
  final S s;
  final VoidCallback onToggleCollapse;
  final VoidCallback onToggleSortLatency;
  final VoidCallback onLocateSelected;
  final VoidCallback onToggleHideTimedOut;
  final VoidCallback onTestGroup;

  @override
  Widget build(BuildContext context) {
    final tokens = CmTokens.of(context);
    final type = (groupData['type'] ?? '').toString();
    final now = (groupData['now'] ?? '').toString();
    final count = (groupData['all'] as List? ?? const []).length;
    return CmSurface(
      radius: CmTheme.controlRadius,
      color: tokens.bgSurface,
      child: InkWell(
        onTap: canCollapse ? onToggleCollapse : null,
        borderRadius: BorderRadius.circular(CmTheme.controlRadius),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Row(
            children: [
              Flexible(
                child: Text(
                  groupName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              if (type.isNotEmpty)
                CmPillBadge(
                  label: type,
                  color: type == 'Selector'
                      ? tokens.accentSignal
                      : tokens.inkMuted,
                ),
              const SizedBox(width: 8),
              CmPillBadge(label: '$count', tabular: true),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  now,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 12.5, color: tokens.inkMuted),
                ),
              ),
              if (!collapsed)
                IconButton(
                  tooltip: s.t('Scroll to selected proxy', '定位到所选代理'),
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints.tightFor(
                    width: 28,
                    height: 28,
                  ),
                  icon: Icon(
                    Icons.my_location,
                    size: 16,
                    color: tokens.inkMuted,
                  ),
                  onPressed: onLocateSelected,
                ),
              IconButton(
                tooltip: s.t('Sort by latency', '按延迟排序'),
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints.tightFor(
                  width: 28,
                  height: 28,
                ),
                icon: Icon(
                  Icons.sort,
                  size: 16,
                  color: sortedByLatency
                      ? tokens.accentSignal
                      : tokens.inkMuted,
                ),
                onPressed: onToggleSortLatency,
              ),
              IconButton(
                tooltip: s.t('Show/Hide timed-out proxies', '显示或隐藏超时节点'),
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints.tightFor(
                  width: 28,
                  height: 28,
                ),
                icon: Icon(
                  hideTimedOut
                      ? Icons.visibility_off
                      : Icons.filter_alt_outlined,
                  size: 16,
                  color: hideTimedOut ? tokens.accentSignal : tokens.inkMuted,
                ),
                onPressed: onToggleHideTimedOut,
              ),
              IconButton(
                tooltip: s.t('Test latency', '测试延迟'),
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints.tightFor(
                  width: 28,
                  height: 28,
                ),
                icon: Icon(Icons.speed, size: 17, color: tokens.accentSignal),
                onPressed: onTestGroup,
              ),
              if (canCollapse)
                Icon(
                  collapsed ? Icons.expand_more : Icons.expand_less,
                  size: 18,
                  color: tokens.inkMuted,
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ProxyTile extends StatelessWidget {
  const _ProxyTile({
    super.key,
    required this.name,
    required this.info,
    required this.selected,
    required this.selectable,
    required this.testing,
    required this.latency,
    required this.timedOut,
    required this.s,
    required this.onSelect,
    required this.onTest,
    required this.onSecondaryTap,
    required this.onLongPress,
  });

  final String name;
  final Json info;
  final bool selected;
  final bool selectable;
  final bool testing;
  final int latency;
  final bool timedOut;
  final S s;
  final VoidCallback onSelect;
  final VoidCallback onTest;
  final ValueChanged<Offset> onSecondaryTap;
  final VoidCallback onLongPress;

  @override
  Widget build(BuildContext context) {
    final tokens = CmTokens.of(context);
    final pType = (info['type'] ?? '').toString();
    final pNow = (info['now'] ?? '').toString();
    final subtitle = pNow.isNotEmpty ? '$pType ($pNow)' : pType;
    final isBuiltin =
        const {'DIRECT', 'REJECT', 'COMPATIBLE', 'PASS'}.contains(name) ||
        const {'Direct', 'Reject', 'Compatible', 'Pass'}.contains(pType);

    final Color latencyColor;
    if (timedOut) {
      latencyColor = tokens.error;
    } else if (latency >= 600) {
      latencyColor = tokens.error;
    } else if (latency >= 250) {
      latencyColor = tokens.caution;
    } else if (latency > 0) {
      latencyColor = tokens.accentSignal;
    } else {
      latencyColor = tokens.inkMuted;
    }

    final latencyText = testing
        ? '… ms'
        : latency > 0
        ? '$latency ms'
        : timedOut
        ? s.t('delay timeout', '测速超时')
        : s.t('Check', '测速');

    final minTapH = Theme.of(context).visualDensity == VisualDensity.standard
        ? 48.0
        : 0.0;

    return GestureDetector(
      onSecondaryTapDown: (d) => onSecondaryTap(d.globalPosition),
      onLongPress: onLongPress,
      child: Material(
        color: tokens.bgSurface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(CmTheme.panelRadius),
          side: BorderSide(
            color: selected ? tokens.accentSignal : tokens.border,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: Row(
          children: [
            Container(
              width: 4,
              color: selected ? tokens.accentSignal : Colors.transparent,
            ),
            Expanded(
              child: InkWell(
                onTap: selectable ? onSelect : null,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(8, 4, 4, 4),
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 13.5,
                          fontWeight: selected
                              ? FontWeight.w600
                              : FontWeight.w500,
                          color: tokens.inkPrimary,
                        ),
                      ),
                      const SizedBox(height: 1),
                      Row(
                        children: [
                          if (subtitle.isNotEmpty)
                            Flexible(
                              child: Text(
                                subtitle,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 11,
                                  color: tokens.inkMuted,
                                ),
                              ),
                            ),
                          if (info['udp'] == true) ...[
                            const SizedBox(width: 4),
                            Text(
                              'UDP',
                              textScaler: MediaQuery.textScalerOf(context)
                                  .clamp(maxScaleFactor: 1.4),
                              style: TextStyle(
                                fontSize: 10,
                                fontWeight: FontWeight.w500,
                                color: tokens.inkMuted,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),
            if (!isBuiltin || latency > 0 || timedOut)
              InkWell(
                onTap: isBuiltin ? null : onTest,
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    minWidth: minTapH > 0 ? 48.0 : 0.0,
                    minHeight: minTapH,
                  ),
                  child: Center(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 6,
                      ),
                      child: Text(
                        latencyText,
                        textScaler: MediaQuery.textScalerOf(context)
                            .clamp(maxScaleFactor: 1.4),
                        style: CmTheme.tabular(
                          TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w500,
                            color: latencyColor,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
