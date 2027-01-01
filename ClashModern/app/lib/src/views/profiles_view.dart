import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../core/app_state.dart';
import '../core/models.dart';
import '../core/protocol.dart';
import '../i18n/strings.dart';
import '../theme/theme.dart';
import '../widgets/cm_widgets.dart';
import 'core_tools_dialogs.dart';
import 'profile_editor_view.dart';

class ProfilesView extends StatefulWidget {
  const ProfilesView({super.key, required this.app});

  final AppState app;

  @override
  State<ProfilesView> createState() => _ProfilesViewState();
}

class _ProfilesViewState extends State<ProfilesView> {
  final _urlCtrl = TextEditingController();

  @override
  void dispose() {
    _urlCtrl.dispose();
    super.dispose();
  }

  Future<void> _importLocal() async {
    final path = await widget.app.shell.pickYamlFile();
    if (path != null) {
      await widget.app.importProfilePaths([path]);
    }
  }

  Future<void> _showConvertDialog() async {
    if (!widget.app.subconverterAvailable) return;
    final urlCtrl = TextEditingController();
    var target = 'clash';
  final s = S(widget.app.zh);
    try {
      await showDialog<void>(
        context: context,
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, setLocal) => AlertDialog(
            title: Text(s.t('Convert Subscription', '转换订阅')),
            content: SizedBox(
              width: 420,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  TextField(
                    controller: urlCtrl,
                    decoration: const InputDecoration(labelText: 'URL'),
                    autofocus: true,
                  ),
                  const SizedBox(height: 12),
                  DropdownButtonFormField<String>(
                    value: target,
                    decoration: InputDecoration(
                      labelText: s.t('Target', '目标'),
                    ),
                    items: const [
                      DropdownMenuItem(value: 'clash', child: Text('clash')),
                      DropdownMenuItem(
                        value: 'clashr',
                        child: Text('clashr'),
                      ),
                    ],
                    onChanged: (v) => setLocal(() => target = v ?? 'clash'),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: Text(s.t('Cancel', '取消')),
              ),
              TextButton(
                onPressed: () {
                  Navigator.pop(ctx);
                  unawaited(
                    widget.app.convertDownloadProfile(
                      urlCtrl.text,
                      target: target,
                    ),
                  );
                },
                child: Text(s.t('Download', '下载')),
              ),
            ],
          ),
        ),
      );
    } finally {
      urlCtrl.dispose();
    }
  }

  Future<void> _showProfileActions(
    BuildContext context,
    Json profile,
    int index,
    Offset? globalPos,
  ) async {
    final app = widget.app;
    final s = S(app.zh);
    final id = (profile['time'] ?? '').toString();

    // Resolve the overlay render box before any async gap so the popup
    // position never touches an unmounted BuildContext.
    final RenderBox? overlay =
        Overlay.of(context).context.findRenderObject() as RenderBox?;

    Json info;
    try {
      info = await app.core.profileInfo(id: id);
    } catch (e) {
      app.notify(e.toString());
      return;
    }
    if (!context.mounted) return;

    final remote = (info['url']?.toString() ?? '').isNotEmpty;
    final hasHome = (info['homeWeb']?.toString() ?? '').isNotEmpty;

    final actions = <(String, IconData, String)>[
      if (hasHome) ('home', Icons.home_outlined, s.t('Open web page', '打开主页')),
      ('edit', Icons.edit_outlined, s.t('Edit', '编辑')),
      if (!app.isAndroid)
        ('external', Icons.open_in_new, s.t('Edit externally', '外部编辑器打开')),
      if (remote) ('refresh', Icons.refresh, s.t('Update', '更新')),
      if (!app.isAndroid)
        ('reveal', Icons.folder_outlined, s.t('Show in folder', '在文件夹中显示')),
      if (remote) ('diff', Icons.merge_type, s.t('Diff', '差异对比')),
      ('proxies', Icons.hub_outlined, s.t('Proxies', '代理')),
      ('rules', Icons.rule, s.t('Rules', '规则')),
      ('copy', Icons.content_copy, s.t('Copy', '复制')),
      if (remote) ...[
        ('qr', Icons.qr_code, s.t('QRCode', '二维码')),
        ('parsers', Icons.account_tree_outlined, s.t('Parsers', '预处理器')),
      ],
      ('action', Icons.code, s.t('Run script', '运行脚本')),
      ('settings', Icons.tune, s.t('Settings', '设置')),
      ('delete', Icons.delete_outline, s.t('Delete', '删除')),
    ];

    String? picked;
    if (globalPos != null && !app.isAndroid && overlay != null) {
      picked = await showMenu<String>(
        context: context,
        position: RelativeRect.fromRect(
          Rect.fromLTWH(globalPos.dx, globalPos.dy, 1, 1),
          Offset.zero & overlay.size,
        ),
        items: [
          for (final a in actions)
            PopupMenuItem<String>(
              value: a.$1,
              height: 36,
              child: Row(
                children: [
                  Icon(a.$2, size: 16),
                  const SizedBox(width: 10),
                  Text(a.$3, style: const TextStyle(fontSize: 13)),
                ],
              ),
            ),
        ],
      );
    } else {
      picked = await showModalBottomSheet<String>(
        context: context,
        isScrollControlled: true,
        builder: (ctx) => SafeArea(
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(ctx).height * 0.72,
            ),
            child: ListView(
              shrinkWrap: true,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 14, 16, 8),
                  child: Text(
                    (profile['name'] ?? id).toString(),
                    style: const TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                const Divider(height: 1),
                for (final a in actions)
                  ListTile(
                    leading: Icon(a.$2, size: 20),
                    title: Text(a.$3),
                    onTap: () => Navigator.pop(ctx, a.$1),
                  ),
              ],
            ),
          ),
        ),
      );
    }

    if (picked == null || !context.mounted) return;
    switch (picked) {
      case 'home':
        await app.operate(() => app.core.profileHome(id: id));
      case 'external':
        await app.operate(() => app.core.profileExternal(id: id));
      case 'reveal':
        await app.operate(() => app.core.profileReveal(id: id));
      case 'edit':
        final old = await app.operate(() => app.core.read(id: id));
        if (old == null || !context.mounted) return;
        final text = await editDocumentContent(
          context,
          app,
          title: (profile['name'] ?? id).toString(),
          content: old,
          ext: 'yaml',
          internalOnly: true,
        );
        if (text != null) {
          await app.operate(() async {
            await app.core.edit(id: id, text: text);
            // Text edits only persist the profile file; reload the running
            // config when this is the active profile (core contract: no
            // automatic re-apply on edit).
            await app.refreshActiveProfile(id);
          });
        }
      case 'refresh':
        await app.refreshProfile(id);
      case 'diff':
        await _showDiffDialog(context, id);
      case 'proxies':
      case 'rules':
        await app.openProfileSectionsEditor(id, rulesView: picked == 'rules');
      case 'copy':
        final name = await showCmPrompt(
          context,
          title: s.t('Copy profile', '复制配置'),
          initial: '',
          saveLabel: s.t('Save', '保存'),
          cancelLabel: s.t('Cancel', '取消'),
        );
        if (name != null) {
          await app.operate(() => app.core.profileCopy(id: id, name: name));
        }
      case 'qr':
        await _showQrDialog(context, profile);
      case 'parsers':
        await _showParsersDialog(context, id);
      case 'action':
        await app.operate(() async {
          final res = await app.core.runAction(key: 'profile', id: id);
          if (res != null) app.notify(res.toString());
        });
      case 'settings':
        final labels = <String, String>{
          'name': s.t('Name', '名称'),
          'url': 'URL',
          'headers': s.t('Headers', '请求头'),
          'interval': s.t('Update Interval (hour)', '更新间隔（小时）'),
          'cron': s.t('Update Cron (UNIX)', '定时更新（UNIX Cron）'),
        };
        final form = await showGeneralFieldsDialog(
          context,
          title: s.t('Edit profile information', '编辑配置信息'),
          initial: {for (final e in labels.entries) e.value: info[e.key] ?? ''},
          s: s,
          multiline: {labels['headers']!},
        );
        if (form != null) {
          await app.operate(
            () => app.core.profileSettings(
              id: id,
              value: <String, dynamic>{
                for (final e in labels.entries) e.key: form[e.value],
              },
            ),
          );
        }
      case 'delete':
        final ok = await showCmConfirm(
          context,
          message: s.t(
            'Are you sure to delete "${profile['name']}"?',
            '确定删除“${profile['name']}”吗？',
          ),
          confirmLabel: s.t('Delete', '删除'),
          cancelLabel: s.t('Cancel', '取消'),
          danger: true,
        );
        if (ok) {
          await app.operate(() => app.core.delete(id: id));
        }
    }
  }

  Future<void> _showDiffDialog(BuildContext context, String id) async {
    final app = widget.app;
    final s = S(app.zh);
    Json diff;
    try {
      diff = await app.core.profileDiff(id: id) ?? <String, dynamic>{};
    } catch (e) {
      app.notify(e.toString());
      return;
    }
    if (!context.mounted) return;
    final exists = diff['exists'] == true;
    final choice = await showCmChoiceDialog(
      context,
      title: s.t('Diff', '差异对比'),
      items: exists
          ? [s.t('Make changes', '修改'), s.t('Delete diff files', '删除差异文件')]
          : [s.t('Init diff files', '初始化差异文件')],
    );
    if (choice == null || !context.mounted) return;
    if (choice == 1) {
      final yes = await showCmConfirm(
        context,
        message: s.t('Are you sure to delete diff files?', '确定删除差异文件？'),
        confirmLabel: s.t('Delete', '删除'),
        cancelLabel: s.t('Cancel', '取消'),
        danger: true,
      );
      if (yes) {
        await app.operate(() => app.core.profileDiff(id: id, key: 'delete'));
      }
      return;
    }
    if (!exists) {
      diff =
          await app.core.profileDiff(id: id, key: 'init') ??
          <String, dynamic>{};
    }
    if (!context.mounted) return;
    var change = (diff['change'] ?? '').toString();
    final fontSize = (app.settings['editorFontSize'] as num? ?? 13).toDouble();
    final save = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(s.t('3-Way Merge Diff', '差异合并编辑器')),
        content: SizedBox(
          width: 720,
          height: 360,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: SingleChildScrollView(
                  child: SelectableText(
                    (diff['base'] ?? '').toString(),
                    style: TextStyle(
                      fontFamily: 'monospace',
                      fontSize: fontSize,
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
                  style: TextStyle(fontFamily: 'monospace', fontSize: fontSize),
                  onChanged: (v) => change = v,
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(s.t('Cancel', '取消')),
          ),
          CmActionButton(
            label: s.t('Save', '保存'),
            primary: true,
            onPressed: () => Navigator.pop(ctx, true),
          ),
        ],
      ),
    );
    if (save == true) {
      await app.operate(
        () => app.core.profileDiff(id: id, key: 'save', text: change),
      );
    }
  }

  Future<void> _showQrDialog(BuildContext context, Json profile) async {
    final app = widget.app;
    final s = S(app.zh);
    var scheme = true;
    Future<String> load() => app.core.profileQr(
      id: profile['time']?.toString(),
      key: scheme ? 'scheme' : '',
    );
    var encoded = load();
    final url = (profile['url'] ?? '').toString();

    await showDialog<void>(
      context: context,
      builder: (_) => StatefulBuilder(
        builder: (ctx, refresh) => Dialog(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(18),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  FutureBuilder<String>(
                    future: encoded,
                    builder: (_, snap) {
                      if (snap.hasError) {
                        return Text(snap.error.toString());
                      }
                      if (!snap.hasData) {
                        return const SizedBox(
                          width: 220,
                          height: 220,
                          child: Center(child: CircularProgressIndicator()),
                        );
                      }
                      return Image.memory(
                        base64Decode(snap.data!),
                        width: 220,
                        height: 220,
                        filterQuality: FilterQuality.none,
                      );
                    },
                  ),
                  const SizedBox(height: 10),
                  SelectableText(
                    scheme
                        ? 'clash://install-config?url=${Uri.encodeComponent(url)}'
                        : url,
                    style: const TextStyle(fontSize: 12),
                  ),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    alignment: WrapAlignment.center,
                    children: [
                      CmActionButton(
                        label: scheme
                            ? s.t('Remove Scheme', '移除协议前缀')
                            : s.t('Include Scheme', '包含协议前缀'),
                        compact: true,
                        onPressed: () => refresh(() {
                          scheme = !scheme;
                          encoded = load();
                        }),
                      ),
                      CmActionButton(
                        label: s.t('Close', '关闭'),
                        compact: true,
                        onPressed: () => Navigator.pop(ctx),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _showParsersDialog(BuildContext context, String id) async {
    final app = widget.app;
    final s = S(app.zh);
    final matches = await app.operate(() => app.core.profileParsers(id: id));
    if (matches == null || !context.mounted) return;
    final title = app.zh
        ? '找到 ${matches.length} 个匹配的预处理器'
        : 'Found ${matches.length} matching parsers';
    final choice = await showCmChoiceDialog(
      context,
      title: title,
      items: [s.t('Edit Parsers', '编辑预处理器'), s.t('OK', '确定')],
      detail: matches
          .asMap()
          .entries
          .map((e) => '${e.key + 1}. ${e.value}')
          .join('\n'),
    );
    if (choice == 0 && context.mounted) {
      final text = await editDocumentContent(
        context,
        app,
        title: s.t('Parsers', '预处理器'),
        content: (app.settings['profileParsersText'] ?? 'parsers: # array\n')
            .toString(),
        ext: 'yaml',
        internalOnly: true,
      );
      if (text != null) {
        await app.setSetting('profileParsersText', text);
      }
    }
  }

  (String host, String age, bool stale) _subtitleParts(Json f, S s) {
    final url = (f['url'] ?? '').toString();
    final uri = url.isEmpty ? null : Uri.tryParse(url);
    final host = url.isEmpty
        ? s.t('Local file', '本地文件')
        : uri == null || (uri.host).isEmpty
        ? s.t('Empty host', '无主机名')
        : uri.host;
    final time = appTime(f['time']);
    if (time == null) return (host, '', false);
    final age = widget.app.now.difference(
      DateTime.fromMillisecondsSinceEpoch(time * 1000),
    );
    final rel = time == 0
        ? s.t('Missing file', '文件缺失')
        : age.inDays > 0
        ? s.t('${age.inDays}d ago', '${age.inDays} 天前')
        : age.inHours > 0
        ? s.t('${age.inHours}h ago', '${age.inHours} 小时前')
        : age.inMinutes > 0
        ? s.t('${age.inMinutes}m ago', '${age.inMinutes} 分钟前')
        : s.t('just now', '刚刚');
    final interval = (f['interval'] as num?)?.toInt() ?? 0;
    final stale = interval > 0 && time > 0 && age.inHours >= interval;
    return (host, rel, stale);
  }

  int? appTime(dynamic id) => (widget.app.profileTimes[id] as num?)?.toInt();

  @override
  Widget build(BuildContext context) {
    final app = widget.app;
    final s = S(app.zh);
    final tokens = CmTokens.of(context);

    if (app.editorModel != null) {
      return ProfileEditorView(
        key: ValueKey((app.editingProfileId, app.editingRules)),
        model: app.editorModel!,
        rulesView: app.editingRules,
        zh: app.zh,
        onCancel: app.closeProfileEditor,
        onRefreshProvider: (name) => app.core.refreshRuleProvider(name: name),
        onSave: app.saveProfileEditor,
      );
    }

    final downloadLabel = switch (app.downloadButtonState) {
      'loading' => s.t('Downloading', '下载中'),
      'success' => s.t('Success', '成功'),
      'error' => s.t('Error', '失败'),
      _ => s.t('Download', '下载'),
    };

    return app.shell.wrapDropTarget(
      onFilesDropped: (paths) => app.importProfilePaths(paths),
      child: LayoutBuilder(
        builder: (ctx, box) {
          final compact = box.maxWidth < CmTheme.mobileBreakpoint;
          final hPad = compact ? 14.0 : 20.0;
          final cols = compact
              ? 1
              : ((box.maxWidth - hPad * 2 + 12) / 310).floor().clamp(1, 4);

          return Column(
            children: [
              CmPageHeader(
                horizontalPadding: hPad,
                height: compact ? 104 : CmTheme.pageHeaderHeight,
                child: compact
                    ? Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          _UrlInputField(
                            controller: _urlCtrl,
                            s: s,
                            onSubmitted: (_) =>
                                app.downloadProfile(_urlCtrl.text),
                          ),
                          const SizedBox(height: 8),
                          LayoutBuilder(
                            builder: (ctx, inner) {
                              Widget button(
                                String label, {
                                bool primary = false,
                                bool danger = false,
                                VoidCallback? onPressed,
                              }) => CmActionButton(
                                label: label,
                                primary: primary,
                                danger: danger,
                                compact: true,
                                onPressed: onPressed,
                              );
                              final download = button(
                                downloadLabel,
                                primary: app.downloadButtonState != 'error',
                                danger: app.downloadButtonState == 'error',
                                onPressed: app.busy
                                    ? null
                                    : () => app.downloadProfile(_urlCtrl.text),
                              );
                              final updateAll = button(
                                s.t('Update All', '全部更新'),
                                onPressed: app.busy
                                    ? null
                                    : app.refreshAllProfiles,
                              );
                              final importBtn = button(
                                s.t('Import', '导入'),
                                onPressed: app.busy ? null : _importLocal,
                              );
                              final convertBtn = app.subconverterAvailable
                                  ? button(
                                      s.t('Convert', '转换'),
                                      onPressed: app.busy ? null : _showConvertDialog,
                                    )
                                  : null;
                              // Large fonts overflow the three-button row on
                              // small phones; wrap instead of clipping.
                              if (inner.maxWidth <
                                  (convertBtn != null ? 400 : 340) *
                                      MediaQuery.textScalerOf(ctx).scale(1.0)) {
                                return Wrap(
                                  spacing: 6,
                                  runSpacing: 8,
                                  children: [
                                    download,
                                    updateAll,
                                    importBtn,
                                    if (convertBtn != null) convertBtn,
                                  ],
                                );
                              }
                              return Row(
                                children: [
                                  Expanded(child: download),
                                  const SizedBox(width: 6),
                                  updateAll,
                                  const SizedBox(width: 6),
                                  importBtn,
                                  if (convertBtn != null) ...[
                                    const SizedBox(width: 6),
                                    convertBtn,
                                  ],
                                ],
                              );
                            },
                          ),
                        ],
                      )
                    : Row(
                        children: [
                          Expanded(
                            child: _UrlInputField(
                              controller: _urlCtrl,
                              s: s,
                              onSubmitted: (_) =>
                                  app.downloadProfile(_urlCtrl.text),
                            ),
                          ),
                          const SizedBox(width: 8),
                          CmActionButton(
                            label: downloadLabel,
                            primary: true,
                            danger: app.downloadButtonState == 'error',
                            onPressed: app.busy
                                ? null
                                : () => app.downloadProfile(_urlCtrl.text),
                          ),
                          const SizedBox(width: 8),
                          CmActionButton(
                            label: s.t('Update All', '全部更新'),
                            onPressed: app.busy ? null : app.refreshAllProfiles,
                          ),
                          const SizedBox(width: 8),
                          CmActionButton(
                            label: s.t('Import', '导入'),
                            onPressed: app.busy ? null : _importLocal,
                          ),
                          if (app.subconverterAvailable) ...[
                            const SizedBox(width: 8),
                            CmActionButton(
                              label: s.t('Convert', '转换'),
                              onPressed: app.busy ? null : _showConvertDialog,
                            ),
                          ],
                        ],
                      ),
              ),
              Expanded(
                child: app.files.isEmpty
                    ? CmEmptyState(
                        icon: Icons.folder_open_outlined,
                        title: s.t('No profiles yet', '暂无配置文件'),
                        subtitle: s.t(
                          'Paste a subscription URL above or import a local YAML file.',
                          '在上方粘贴订阅地址，或导入本地 YAML 配置文件。',
                        ),
                        actionLabel: s.t('Import YAML', '导入配置'),
                        onAction: _importLocal,
                      )
                    : GridView.builder(
                        padding: EdgeInsets.fromLTRB(
                          hPad,
                          14,
                          hPad,
                          cmMobileScrollBottom(context, 24),
                        ),
                        itemCount: app.files.length,
                        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                          crossAxisCount: cols,
                          crossAxisSpacing: 12,
                          mainAxisSpacing: 10,
                          mainAxisExtent: 112,
                        ),
                        itemBuilder: (_, i) {
                          final f = Map<String, dynamic>.from(
                            app.files[i] as Map,
                          );
                          final id = (f['time'] ?? '').toString();
                          final active = app.catalog['index'] == i;
                          final sub = Map<String, dynamic>.from(
                            f['subInfo'] as Map? ?? const {},
                          );
                          final total = (sub['total'] as num?) ?? 0;
                          final used =
                              ((sub['download'] as num?) ?? 0) +
                              ((sub['upload'] as num?) ?? 0);
                          final expire = (sub['expire'] as num?) ?? 0;
                          final expired =
                              expire > 0 &&
                              expire * 1000 < app.now.millisecondsSinceEpoch;
                          final subParts = _subtitleParts(f, s);
                          final isRemote =
                              (f['url']?.toString() ?? '').isNotEmpty;
                          final isRefreshing = app.refreshingProfiles.contains(
                            id,
                          );

                          return GestureDetector(
                            onSecondaryTapDown: (d) => _showProfileActions(
                              ctx,
                              f,
                              i,
                              d.globalPosition,
                            ),
                            onLongPress: () =>
                                _showProfileActions(ctx, f, i, null),
                            child: Container(
                              decoration: BoxDecoration(
                                color: tokens.bgSurface,
                                borderRadius: BorderRadius.circular(
                                  CmTheme.panelRadius,
                                ),
                                border: Border.all(
                                  color: active
                                      ? tokens.accentSignal
                                      : tokens.border,
                                ),
                              ),
                              clipBehavior: Clip.antiAlias,
                              child: Row(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  Container(
                                    width: 4,
                                    color: active
                                        ? tokens.accentSignal
                                        : Colors.transparent,
                                  ),
                                  Expanded(
                                    child: InkWell(
                                      onTap: () => app.selectProfile(id),
                                      child: Padding(
                                        padding: const EdgeInsets.fromLTRB(
                                          12,
                                          10,
                                          8,
                                          10,
                                        ),
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            Row(
                                              children: [
                                                Expanded(
                                                  child: Text(
                                                    (f['name'] ?? id)
                                                        .toString(),
                                                    maxLines: 1,
                                                    overflow:
                                                        TextOverflow.ellipsis,
                                                    style: TextStyle(
                                                      fontSize: 14.5,
                                                      fontWeight: active
                                                          ? FontWeight.w600
                                                          : FontWeight.w500,
                                                    ),
                                                  ),
                                                ),
                                                IconButton(
                                                  tooltip: isRemote
                                                      ? s.t('Update', '更新')
                                                      : s.t('Edit', '编辑'),
                                                  padding: EdgeInsets.zero,
                                                  constraints:
                                                      BoxConstraints.tightFor(
                                                        width: app.isAndroid
                                                            ? 48
                                                            : 30,
                                                        height: app.isAndroid
                                                            ? 48
                                                            : 30,
                                                      ),
                                                  icon: isRefreshing
                                                      ? const SizedBox(
                                                          width: 15,
                                                          height: 15,
                                                          child:
                                                              CircularProgressIndicator(
                                                                strokeWidth: 2,
                                                              ),
                                                        )
                                                      : Icon(
                                                          isRemote
                                                              ? Icons.refresh
                                                              : Icons
                                                                    .edit_outlined,
                                                          size: 16,
                                                          color:
                                                              tokens.inkMuted,
                                                        ),
                                                  onPressed: () {
                                                    if (isRemote) {
                                                      app.refreshProfile(id);
                                                    } else {
                                                      _showProfileActions(
                                                        ctx,
                                                        f,
                                                        i,
                                                        null,
                                                      );
                                                    }
                                                  },
                                                ),
                                                IconButton(
                                                  tooltip: s.t('More', '更多'),
                                                  padding: EdgeInsets.zero,
                                                  constraints:
                                                      BoxConstraints.tightFor(
                                                        width: app.isAndroid
                                                            ? 48
                                                            : 30,
                                                        height: app.isAndroid
                                                            ? 48
                                                            : 30,
                                                      ),
                                                  icon: Icon(
                                                    Icons.more_horiz,
                                                    size: 17,
                                                    color: tokens.inkMuted,
                                                  ),
                                                  onPressed: () =>
                                                      _showProfileActions(
                                                        ctx,
                                                        f,
                                                        i,
                                                        null,
                                                      ),
                                                ),
                                              ],
                                            ),
                                            Row(
                                              children: [
                                                Flexible(
                                                  child: Text(
                                                    subParts.$1,
                                                    maxLines: 1,
                                                    overflow:
                                                        TextOverflow.ellipsis,
                                                    style: TextStyle(
                                                      fontSize: 12,
                                                      color: tokens.inkMuted,
                                                    ),
                                                  ),
                                                ),
                                                if (subParts.$2.isNotEmpty) ...[
                                                  const SizedBox(width: 8),
                                                  Text(
                                                    subParts.$2,
                                                    style: TextStyle(
                                                      fontSize: 12,
                                                      color: subParts.$3
                                                          ? tokens.error
                                                          : tokens.inkMuted,
                                                    ),
                                                  ),
                                                ],
                                              ],
                                            ),
                                            const Spacer(),
                                            if (total > 0) ...[
                                              Row(
                                                children: [
                                                  Flexible(
                                                    child: Text(
                                                      '${formatTraffic(used)} / ${formatTraffic(total)}',
                                                      maxLines: 1,
                                                      overflow:
                                                          TextOverflow.ellipsis,
                                                      style: CmTheme.tabular(
                                                        TextStyle(
                                                          fontSize: 11.5,
                                                          color:
                                                              tokens.inkMuted,
                                                        ),
                                                      ),
                                                    ),
                                                  ),
                                                  const SizedBox(width: 8),
                                                  if (expire > 0)
                                                    Flexible(
                                                      child: Text(
                                                        formatTimestamp(expire)
                                                            .substring(0, 10),
                                                        maxLines: 1,
                                                        overflow: TextOverflow
                                                            .ellipsis,
                                                        textAlign:
                                                            TextAlign.right,
                                                        style: CmTheme.tabular(
                                                          TextStyle(
                                                            fontSize: 11.5,
                                                            color: expired
                                                                ? tokens.error
                                                                : tokens
                                                                      .inkMuted,
                                                          ),
                                                        ),
                                                      ),
                                                    ),
                                                ],
                                              ),
                                              const SizedBox(height: 4),
                                              ClipRRect(
                                                borderRadius:
                                                    BorderRadius.circular(2),
                                                child: LinearProgressIndicator(
                                                  value: (used / total)
                                                      .clamp(0.0, 1.0)
                                                      .toDouble(),
                                                  minHeight: 4,
                                                  color: active
                                                      ? tokens.accentSignal
                                                      : tokens.inkMuted
                                                            .withValues(
                                                              alpha: 0.6,
                                                            ),
                                                  backgroundColor:
                                                      tokens.secondary,
                                                ),
                                              ),
                                            ] else if (expire > 0)
                                              Text(
                                                '${expired ? s.t('Expired', '已到期') : s.t('Expires', '到期时间')} ${formatTimestamp(expire).substring(0, 10)}',
                                                style: CmTheme.tabular(
                                                  TextStyle(
                                                    fontSize: 11.5,
                                                    color: expired
                                                        ? tokens.error
                                                        : tokens.inkMuted,
                                                  ),
                                                ),
                                              ),
                                          ],
                                        ),
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          );
                        },
                      ),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _UrlInputField extends StatelessWidget {
  const _UrlInputField({
    required this.controller,
    required this.s,
    required this.onSubmitted,
  });

  final TextEditingController controller;
  final S s;
  final ValueChanged<String> onSubmitted;

  @override
  Widget build(BuildContext context) {
    final tokens = CmTokens.of(context);
    return SizedBox(
      height: 38,
      child: TextField(
        controller: controller,
        onSubmitted: onSubmitted,
        style: TextStyle(fontSize: 13.5, color: tokens.inkPrimary),
        decoration: InputDecoration(
          isDense: true,
          filled: true,
          fillColor: tokens.bgSurface,
          hintText: s.t('Download from a URL', '从订阅地址下载'),
          hintStyle: TextStyle(fontSize: 13.5, color: tokens.inkMuted),
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 10,
            vertical: 9,
          ),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(CmTheme.controlRadius),
            borderSide: BorderSide(color: tokens.border),
          ),
          focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(CmTheme.controlRadius),
            borderSide: BorderSide(color: tokens.accentSignal),
          ),
          suffixIcon: ValueListenableBuilder(
            valueListenable: controller,
            builder: (_, v, _) => IconButton(
              tooltip: v.text.isEmpty ? s.t('Paste', '粘贴') : s.t('Clear', '清空'),
              icon: Icon(
                v.text.isEmpty ? Icons.content_paste : Icons.close,
                size: 16,
                color: tokens.inkMuted,
              ),
              onPressed: () async {
                if (v.text.isNotEmpty) {
                  controller.clear();
                } else {
                  final text = (await Clipboard.getData('text/plain'))?.text;
                  if (!context.mounted) return;
                  controller.text = text ?? '';
                }
              },
            ),
          ),
        ),
      ),
    );
  }
}
