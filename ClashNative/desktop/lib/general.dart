// ignore_for_file: deprecated_member_use

part of 'main.dart';

class _GeneralRow extends StatefulWidget {
  const _GeneralRow({
    required this.height,
    required this.dark,
    required this.child,
  });
  final double height;
  final bool dark;
  final Widget child;
  @override
  State<_GeneralRow> createState() => _GeneralRowState();
}

class _GeneralRowState extends State<_GeneralRow> {
  bool hovered = false;
  @override
  Widget build(BuildContext context) => MouseRegion(
    onEnter: (_) => setState(() => hovered = true),
    onExit: (_) => setState(() => hovered = false),
    child: AnimatedContainer(
      duration: const Duration(milliseconds: 180),
      height: widget.height,
      padding: const EdgeInsets.symmetric(horizontal: 20),
      decoration: BoxDecoration(
        color: hovered
            ? (widget.dark ? const Color(0xff606068) : const Color(0xfff1f1f1))
            : Colors.transparent,
        borderRadius: BorderRadius.circular(3),
      ),
      child: widget.child,
    ),
  );
}

class _MixinInfoButton extends StatefulWidget {
  const _MixinInfoButton({
    required this.dark,
    required this.message,
    required this.docsLabel,
    required this.onDocs,
  });
  final bool dark;
  final String message, docsLabel;
  final VoidCallback onDocs;
  @override
  State<_MixinInfoButton> createState() => _MixinInfoButtonState();
}

class _MixinInfoButtonState extends State<_MixinInfoButton> {
  OverlayEntry? entry;
  Timer? delayTimer, closeTimer;

  @override
  void dispose() {
    delayTimer?.cancel();
    closeTimer?.cancel();
    entry?.remove();
    entry = null;
    super.dispose();
  }

  void showPopover() {
    closeTimer?.cancel();
    if (entry != null) return;
    final box = context.findRenderObject() as RenderBox?;
    if (box == null || !box.attached) return;
    final pos = box.localToGlobal(Offset.zero);
    entry = OverlayEntry(
      builder: (_) => Positioned(
        left: pos.dx + 22,
        top: pos.dy,
        child: Focus(
          autofocus: true,
          onKeyEvent: (_, e) {
            if (e is KeyDownEvent &&
                e.logicalKey == LogicalKeyboardKey.escape) {
              hideImmediate();
              return KeyEventResult.handled;
            }
            return KeyEventResult.ignored;
          },
          child: MouseRegion(
            onEnter: (_) => closeTimer?.cancel(),
            onExit: (_) => scheduleClose(),
            child: Material(
              color: widget.dark ? const Color(0xff686675) : Colors.white,
              elevation: 6,
              shadowColor: Colors.black38,
              borderRadius: BorderRadius.circular(6),
              child: Container(
                width: 300,
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 8,
                ),
                child: Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      widget.message,
                      style: TextStyle(
                        fontSize: 13.5,
                        color: widget.dark
                            ? Colors.white
                            : const Color(0xff17224f),
                      ),
                    ),
                    InkWell(
                      onTap: () {
                        hideImmediate();
                        widget.onDocs();
                      },
                      child: Text(
                        widget.docsLabel,
                        style: const TextStyle(
                          fontSize: 13.5,
                          color: Color(0xff8abdf8),
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
    Overlay.of(context, rootOverlay: true).insert(entry!);
  }

  void hideImmediate() {
    delayTimer?.cancel();
    closeTimer?.cancel();
    entry?.remove();
    entry = null;
  }

  void scheduleClose() {
    delayTimer?.cancel();
    closeTimer?.cancel();
    closeTimer = Timer(const Duration(milliseconds: 160), hideImmediate);
  }

  @override
  Widget build(BuildContext context) => MouseRegion(
    onEnter: (_) {
      closeTimer?.cancel();
      delayTimer?.cancel();
      delayTimer = Timer(const Duration(milliseconds: 450), showPopover);
    },
    onExit: (_) => scheduleClose(),
    child: InkWell(
      onTap: () => entry == null ? showPopover() : hideImmediate(),
      borderRadius: BorderRadius.circular(5),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
        child: Icon(
          Icons.info,
          size: 16,
          semanticLabel: widget.message,
          color:
              (widget.dark ? const Color(0xffc2c8ce) : const Color(0xff2c3e50))
                  .withValues(alpha: .7),
        ),
      ),
    ),
  );
}

extension _GeneralView on _ClientState {
  Widget general() => LayoutBuilder(
    builder: (ctx, box) {
      final dark = Theme.of(ctx).brightness == Brightness.dark;
      final muted = dark ? const Color(0xffa7a7aa) : const Color(0xff909096);
      const green = Color(0xff41b883);
      Widget link(String text, VoidCallback action) => InkWell(
        onTap: busy ? null : action,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 3),
          child: Text(
            text,
            style: TextStyle(
              fontSize: 15,
              letterSpacing: 0,
              color: dark ? Colors.white : Colors.black,
              fontWeight: FontWeight.w400,
              decoration: TextDecoration.underline,
              decorationStyle: TextDecorationStyle.dashed,
              decorationColor: muted,
            ),
          ),
        ),
      );
      Widget icon(
        IconData glyph,
        String tip,
        VoidCallback action, {
        Color? color,
        double width = 34,
      }) => IconButton(
        tooltip: tip,
        onPressed: busy ? null : action,
        visualDensity: VisualDensity.standard,
        padding: EdgeInsets.zero,
        constraints: BoxConstraints.tightFor(width: width, height: 28),
        icon: Icon(
          glyph,
          size: 16,
          color: color ?? (dark ? Colors.white : const Color(0xff2c3e50)),
        ),
      );
      Widget group(List<Widget> items) =>
          Row(mainAxisSize: MainAxisSize.min, children: items);
      Widget line(
        String text,
        Widget action, {
        List<Widget> tools = const [],
      }) => Row(
        children: [
          Text(
            text,
            style: const TextStyle(
              fontSize: 17.6,
              fontWeight: FontWeight.w500,
              letterSpacing: 0,
            ),
          ),
          if (tools.isNotEmpty) const SizedBox(width: 7),
          ...tools,
          const Spacer(),
          action,
        ],
      );
      Widget toggle(bool on, VoidCallback change) =>
          toggleControl(on, busy ? null : change);
      final random = settings['randomMixedPort'] == true;
      final version = (state['version']?['version'] ?? '').toString().trim();
      final level = (settings['log-level'] ?? 'info').toString();
      final service = serviceHealthy && state['connected'] == true;
      final needUpdate = state['serviceNeedUpdate'] == true;
      final tun = settings['tun']?['enable'] == true;
      final rows = [
        line(
          tr('Port', '端口'),
          group([
            icon(Icons.terminal, tr('terminal', '终端'), terminalMenu, width: 38),
            icon(
              random ? Icons.sync : Icons.sync_disabled,
              tr('random mixed port', '随机混合端口'),
              () => setting('randomMixedPort', !random),
              color: random ? green : muted,
              width: 38,
            ),
            const SizedBox(width: 8),
            link('${settings['mixed-port'] ?? ''}', editPort),
          ]),
        ),
        line(
          tr('Allow LAN', '允许局域网连接'),
          toggle(
            settings['allow-lan'] == true,
            () {
              unawaited(() async {
                final current = settings['allow-lan'] == true;
                final next = !current;
                if (shouldConfirmAllowLanEnable(next: next, current: current)) {
                  final ok = await confirm(
                    tr(
                      'Allow LAN exposes the mixed port on non-loopback interfaces. Continue?',
                      '允许局域网会把混合端口暴露到非回环网卡。是否继续？',
                    ),
                  );
                  if (!ok) return;
                }
                setting('allow-lan', next);
              }());
            },
          ),
          tools: [
            icon(
              Icons.device_hub,
              tr('network interfaces', '网络接口'),
              showInterfaces,
            ),
          ],
        ),
        line(
          tr('Log Level', '日志级别'),
          link(optionLabel(level), () async {
            const values = ['silent', 'error', 'warning', 'info', 'debug'];
            final i = await generalChoice(
              tr('Change Log Level', '更改日志级别'),
              values.map(optionLabel).toList(),
              detail: tr(
                'silent will prevent .log file to generate on next startup',
                '设为静默后，下次启动将不再生成日志文件。',
              ),
            );
            if (i != null) setting('log-level', values[i]);
          }),
        ),
        line(
          'IPv6',
          toggle(
            settings['ipv6'] == true,
            () => setting('ipv6', settings['ipv6'] != true),
          ),
        ),
        line(
          tr('Clash Core', 'Clash 内核'),
          link(
            version.isEmpty ? 'Meta.Core' : 'Meta.Core $version',
            () => operate(() => api.call('dashboard')),
          ),
          tools: [
            if (Platform.isWindows)
              icon(
                firewallChecking
                    ? Icons.edit
                    : firewallEnabled
                    ? Icons.verified_user
                    : Icons.gpp_maybe,
                tr(
                  'add firewall rules(for Allow LAN and system stack)',
                  '添加防火墙规则（用于允许局域网连接与 system 协议栈）',
                ),
                changeFirewall,
                color: firewallEnabled ? green : muted,
              ),
            icon(
              Icons.memory,
              tr(
                'Preview the final configuration file that was submitted to Clash Core',
                '预览最终提交给 Clash 内核的完整配置',
              ),
              previewConfig,
            ),
            icon(
              Icons.dns,
              tr('Resolve a host using Clash core', '使用 Clash 内核解析主机'),
              dnsDialog,
            ),
            icon(
              Icons.play_arrow,
              tr('Test script using by Script mode', '测试 Script 模式的脚本'),
              scriptDialog,
            ),
          ],
        ),
        line(
          tr('Home Directory', '主目录'),
          link(
            tr('Open Folder', '打开目录'),
            () => operate(() => api.call('open-folder')),
          ),
        ),
        if (!Platform.isWindows)
          line(
            tr('GeoIP Database', 'GeoIP 数据库'),
            link(
              geoProgress == 100
                  ? tr('Restarting core…', '正在重启内核…')
                  : geoProgress != null
                  ? "${tr('Updating', '正在更新')}… ($geoProgress%)"
                  : (state['geoModified'] ?? 0) > 0
                  ? stamp(state['geoModified']).substring(0, 16)
                  : tr('Update', '更新'),
              geoDialog,
            ),
          ),
        if (Platform.isWindows) ...[
          line(
            tr('UWP Loopback', 'UWP 回环'),
            link(
              tr('Launch Helper', '启动助手'),
              () => operate(() async {
                final exe = File(Platform.resolvedExecutable).parent.uri
                    .resolve('native/EnableLoopback.exe')
                    .toFilePath();
                await Process.start('explorer.exe', [
                  exe,
                ], mode: ProcessStartMode.detached);
              }),
            ),
          ),
          line(tr('TAP Device', 'TAP 设备'), link(tr('Manage', '管理'), tapMenu)),
        ],
        line(
          tr('Service Mode', '服务模式'),
          link(tr('Manage', '管理'), () async {
            final i = await generalChoice(
              tr('Service management', '服务管理'),
              [
                tr('Install', '安装'),
                tr('Uninstall', '卸载'),
                if (needUpdate) tr('Update', '更新'),
              ],
              detail:
                  tr(
                    'It might take a while.\nThe APP will be relaunched automatically.\n\nCurrent status: ',
                    '操作可能需要几秒钟，完成后应用将自动重启。\n\n当前状态：',
                  ) +
                  (service ? tr('Active', '运行中') : tr('Inactive', '未运行')),
            );
            if (i == 0 || i == 1) {
              await operate(() => api.call('service-mode', {'value': i == 0}));
            } else if (i == 2) {
              await operate(
                () =>
                    api.call('service-mode', {'value': true, 'key': 'update'}),
              );
            }
          }),
          tools: [
            Icon(
              Icons.public,
              size: 17,
              semanticLabel: !service
                  ? tr("Service Mode inactive", "服务模式未启用")
                  : needUpdate
                  ? tr("Service Mode update available", "服务模式有可用更新")
                  : tr("Service Mode active", "服务模式已启用"),
              color: !service
                  ? muted
                  : needUpdate
                  ? const Color(0xffde5034)
                  : green,
            ),
          ],
        ),
        line(
          tr('TUN Mode', 'TUN 模式'),
          toggle(
            tun,
            () {
              if (!tun && !canTurnTunOn(serviceHealthy: serviceHealthy)) {
                notify(
                  tr(
                    'To enable this mode, please install Service Mode first!',
                    '启用此模式前，请先安装服务模式。',
                  ),
                );
                return;
              }
              setting('tun', {...?settings['tun'] as Json?, 'enable': !tun});
            },
          ),
          tools: [
            Tooltip(
              message: tr(
                'To enable this mode, please install Service Mode first!',
                '启用此模式前，请先安装服务模式。',
              ),
              child: Icon(Icons.info, size: 15, color: muted),
            ),
            icon(Icons.settings, tr('Settings', '设置'), tunDialog),
          ],
        ),
        line(
          tr('Mixin', '混合配置'),
          toggle(
            settings['mixinEnabled'] == true,
            () => setting('mixinEnabled', settings['mixinEnabled'] != true),
          ),
          tools: [
            _MixinInfoButton(
              dark: dark,
              message: tr(
                'Mixin allows you to overwrite the original configuration file.',
                '混合配置允许覆盖原配置文件中的对应字段。',
              ),
              docsLabel: tr('Docs', '文档'),
              onDocs: () => operate(() => api.call('mixin-docs')),
            ),
            icon(Icons.settings, tr('Edit Mixin content', '编辑混合配置'), editMixin),
          ],
        ),
        if (!Platform.isLinux)
          line(
            tr('System Proxy', '系统代理'),
            toggle(systemProxy, () => operate(() => setProxy(!systemProxy))),
          ),
        line(
          Platform.isWindows
              ? tr('Start with Windows', '随 Windows 启动')
              : tr('Start with Linux', '随 Linux 启动'),
          toggle(
            settings['autoLaunch'] == true,
            () => setting('autoLaunch', settings['autoLaunch'] != true),
          ),
        ),
        line(
          tr('Backup', '备份'),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              link(tr('Export', '导出'), () async {
                final opts = await showDialog<Json>(
                  context: context,
                  builder: (_) => _BackupExportDialog(tr: tr),
                );
                if (opts == null || !mounted) return;
                await operate(() async {
                  final res = opts.isEmpty
                      ? await api.call('backup-export')
                      : await api.call('backup-export', opts);
                  final path =
                      (res is Map ? res['path'] : res)?.toString() ?? '';
                  if (path.isNotEmpty) {
                    notify(tr('Backup saved: $path', '备份已保存：$path'));
                  }
                });
              }),
              const SizedBox(width: 12),
              link(tr('Import', '导入'), () async {
                final file = await openFile(
                  acceptedTypeGroups: const [
                    XTypeGroup(label: 'CFW Backup', extensions: ['zip', 'age']),
                  ],
                );
                if (file == null || !mounted) return;
                final isEncrypted = file.path.toLowerCase().endsWith('.age');
                Json? args;
                if (isEncrypted) {
                  final secret = await showDialog<Json>(
                    context: context,
                    builder: (_) => _BackupImportDialog(tr: tr),
                  );
                  if (secret == null || !mounted) return;
                  args = {'path': file.path, ...secret};
                } else {
                  final ok = await showDialog<bool>(
                    context: context,
                    builder: (c) => AlertDialog(
                      title: Text(tr('Import backup', '导入备份')),
                      content: Text(
                        tr(
                          'Restore replaces the current settings, subscription catalog and profile files with the backup contents. Continue?',
                          '恢复备份会用备份内容覆盖当前设置、订阅目录与配置文件。是否继续？',
                        ),
                      ),
                      actions: [
                        TextButton(
                          onPressed: () => Navigator.pop(c, false),
                          child: Text(tr('Cancel', '取消')),
                        ),
                        TextButton(
                          onPressed: () => Navigator.pop(c, true),
                          child: Text(tr('Restore', '恢复')),
                        ),
                      ],
                    ),
                  );
                  if (ok == true) {
                    args = {'path': file.path};
                  }
                }
                if (args != null && mounted) {
                  await operate(() async {
                    await api.call('backup-import', args!);
                    notify(tr('Backup restored', '备份已恢复'));
                  });
                }
              }),
            ],
          ),
        ),
      ];
      final headerHeight = (box.maxHeight * .13).clamp(90.0, 100.0);
      final footer = (box.maxHeight * .077).clamp(32.0, 50.0);
      final height =
          ((box.maxHeight - 10 - headerHeight - footer - 10).clamp(0.0, 590.0) /
                  rows.length)
              .clamp(26.4, 54.0);
      return Column(
        children: [
          const SizedBox(height: 10),
          SizedBox(
            height: headerHeight,
            child: Center(
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Image.asset('assets/cfw.png', width: 90, height: 90),
                    const SizedBox(width: 20),
                    InkWell(
                      onTap: busy ? null : relaunch,
                      child: Text(
                        'Clash for Windows',
                        style: TextStyle(
                          fontSize: 32,
                          fontWeight: FontWeight.w500,
                          color: dark ? Colors.white : const Color(0xff2c3e50),
                        ),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.only(left: 10, top: 15),
                      child: InkWell(
                        onTap: clientVersion,
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.center,
                          children: [
                            const Text(
                              'v $appReleaseVersion',
                              style: TextStyle(fontSize: 16),
                            ),
                            if (settings['showNewVersionIcon'] == true &&
                                state['newClient'] != null)
                              Container(
                                margin: const EdgeInsets.only(left: 6),
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 5,
                                  vertical: 2,
                                ),
                                decoration: BoxDecoration(
                                  color: const Color.fromRGBO(170, 38, 38, .8),
                                  borderRadius: BorderRadius.circular(3),
                                ),
                                child: Text(
                                  tr('New', '新版本'),
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 10.5,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          Expanded(
            child: SingleChildScrollView(
              padding: const EdgeInsets.symmetric(vertical: 5),
              child: Align(
                alignment: Alignment.topCenter,
                child: SizedBox(
                  width: (MediaQuery.sizeOf(ctx).width * .70).clamp(0.0, 650.0),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 5),
                    child: Column(
                      children: [
                        for (final row in rows)
                          _GeneralRow(height: height, dark: dark, child: row),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      );
    },
  );

  Future<int?> generalChoice(
    String title,
    List<String> items, {
    String? detail,
    Widget? extra,
  }) => showDialog<int>(
    context: nav.currentContext!,
    builder: (ctx) => Dialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(2)),
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: (MediaQuery.sizeOf(ctx).width * .5).clamp(330, 650),
        ),
        child: SingleChildScrollView(
          padding: const EdgeInsets.symmetric(vertical: 15, horizontal: 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title, style: const TextStyle(fontSize: 19.2)),
              if (detail != null)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: SelectableText(detail),
                ),
              ?extra,
              const SizedBox(height: 5),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final (i, text) in items.indexed)
                    TextButton(
                      style: TextButton.styleFrom(
                        backgroundColor: const Color(0xff3e3c4d),
                        foregroundColor: Colors.white,
                        minimumSize: const Size(48, 35),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(5),
                        ),
                      ),
                      onPressed: () => Navigator.pop(ctx, i),
                      child: Text(text),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    ),
  );
  Future<Json?> generalFields(
    String title,
    Json initial, {
    String? hint,
    Set<String> hidden = const {},
    Set<String> multiline = const {},
    String? Function(Json)? validate,
  }) {
    final data = Json.from(initial);
    String? problem;
    return showDialog<Json>(
      context: nav.currentContext!,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, refresh) {
          void save() {
            final error = validate?.call(data);
            if (error == null) {
              Navigator.pop(ctx, data);
            } else {
              refresh(() => problem = error);
            }
          }

          return AlertDialog(
            title: Text(title),
            content: SizedBox(
              width: 380,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (final key in data.keys)
                      TextFormField(
                        initialValue: data[key].toString(),
                        obscureText: hidden.contains(key),
                        minLines: multiline.contains(key) ? 2 : 1,
                        maxLines: multiline.contains(key) ? 4 : 1,
                        autofocus: key == data.keys.first,
                        decoration: InputDecoration(labelText: key),
                        onChanged: (v) => data[key] = v,
                        onFieldSubmitted: (_) => save(),
                      ),
                    if (hint != null)
                      Padding(
                        padding: const EdgeInsets.only(top: 12),
                        child: Text(hint),
                      ),
                    if (problem != null)
                      Text(
                        problem!,
                        style: TextStyle(
                          color: Theme.of(ctx).colorScheme.error,
                        ),
                      ),
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: Text(tr('Cancel', '取消')),
              ),
              FilledButton(onPressed: save, child: Text(tr('Save', '保存'))),
            ],
          );
        },
      ),
    );
  }

  Future<void> editPort() async {
    final key = tr('New Port', '新端口');
    final data = await generalFields(
      tr('Change Mixed Port', '更改混合端口'),
      {key: settings['mixed-port']},
      hint: tr('mixed = http + socks', '混合端口同时支持 HTTP 与 SOCKS'),
      validate: (m) {
        final port = int.tryParse(m[key].toString());
        return port == null || port < 0 || port > 65535
            ? tr(
                'Port must be an integer between 0 to 65535',
                '端口必须为 0 至 65535 之间的整数',
              )
            : null;
      },
    );
    if (data != null) setting('mixed-port', int.parse(data[key].toString()));
  }

  // PowerShell 7 is optional on end user machines, so fall back to the inbox shell.
  String? windowsShell() {
    final programFiles =
        Platform.environment['ProgramW6432'] ??
        Platform.environment['ProgramFiles'];
    if (programFiles != null) {
      final modern = File('$programFiles\\PowerShell\\7\\pwsh.exe');
      if (modern.existsSync()) return modern.path;
    }
    final root = Platform.environment['SystemRoot'];
    if (root != null) {
      final legacy = File(
        '$root\\System32\\WindowsPowerShell\\v1.0\\powershell.exe',
      );
      if (legacy.existsSync()) return legacy.path;
    }
    return null;
  }

  String? windowsCmd() {
    final root = Platform.environment['SystemRoot'] ?? r'C:\Windows';
    final cmd = File('$root\\System32\\cmd.exe');
    return cmd.existsSync() ? cmd.path : null;
  }

  String? windowsTerminalExe() {
    final local = Platform.environment['LOCALAPPDATA'];
    if (local != null) {
      final wt = File('$local\\Microsoft\\WindowsApps\\wt.exe');
      if (wt.existsSync()) return wt.path;
    }
    return null;
  }

  Future<void> openWindowsTerminal({
    required int port,
    required String terminal,
    required bool admin,
  }) async {
    if (admin) {
      await windowsAction('Terminal', {
        'port': port,
        'terminal': terminal,
        'admin': true,
      });
      return;
    }
    if (port < 1 || port > 65535) {
      throw StateError('Set a mixed port before opening a terminal.');
    }
    final work =
        Platform.environment['USERPROFILE'] ??
        Platform.environment['HOME'] ??
        '.';
    final proxy = 'http://127.0.0.1:$port';
    final socks = 'socks5://127.0.0.1:$port';
    final env = Map<String, String>.from(Platform.environment)
      ..['http_proxy'] = proxy
      ..['https_proxy'] = proxy
      ..['HTTP_PROXY'] = proxy
      ..['HTTPS_PROXY'] = proxy
      ..['all_proxy'] = socks
      ..['ALL_PROXY'] = socks;
    final cmd = windowsCmd();
    final ps = windowsShell();
    late final String exe;
    var args = <String>[];
    switch (terminal) {
      case 'CMD':
        exe =
            cmd ??
            ps ??
            (throw StateError('No available CMD or PowerShell executable.'));
      case 'PowerShell':
      case 'PowerShell 7':
        exe =
            ps ??
            cmd ??
            (throw StateError('No available PowerShell or CMD executable.'));
      case 'Windows Terminal':
        final wt = windowsTerminalExe();
        if (wt != null) {
          exe = wt;
          args = ['-w', 'new', 'new-tab', '--inheritEnvironment', '-d', work];
        } else {
          exe =
              ps ??
              cmd ??
              (throw StateError('No available terminal executable.'));
        }
      default:
        throw StateError('Unknown terminal.');
    }
    await Process.start(
      exe,
      args,
      workingDirectory: work,
      environment: env,
      mode: ProcessStartMode.detached,
    );
  }

  Future<String> windowsAction(String action, [Json args = const {}]) async {
    final script = File(Platform.resolvedExecutable).parent.uri
        .resolve('native/general-windows.ps1')
        .toFilePath();
    final shell = windowsShell();
    if (shell == null) throw StateError('Windows PowerShell is not available.');
    final result = await Process.run(shell, [
      '-NoProfile',
      '-NonInteractive',
      '-ExecutionPolicy',
      'Bypass',
      '-File',
      script,
      '-Action',
      action,
      '-Edition',
      'Native',
      '-Request',
      base64Encode(utf8.encode(jsonEncode(args))),
    ]);
    if (result.exitCode != 0) throw StateError(result.stderr.toString().trim());
    return result.stdout.toString().trim();
  }

  // The bridge reports the active data directory, which is not always under %APPDATA%.
  Json firewallRequest(String target) => {
    'core': target,
    if (state['home'] is String) 'cores': '${state['home']}\\cores',
  };

  Future<void> checkFirewall(String? target) async {
    firewallTarget = target;
    if (target == null) return;
    try {
      final value = await windowsAction(
        'FirewallStatus',
        firewallRequest(target),
      );
      if (mounted && !exiting && firewallTarget == target) {
        repaint(() => firewallEnabled = value == 'true');
      }
    } catch (_) {
      if (mounted && !exiting && firewallTarget == target) {
        repaint(() => firewallEnabled = false);
      }
    }
  }

  Future<void> changeFirewall() async {
    if (firewallChecking) return;
    repaint(() => firewallChecking = true);
    try {
      await operate(() async {
        final target = state['corePath'] as String;
        final data = firewallRequest(target);
        final exists = await windowsAction('FirewallStatus', data) == 'true';
        await windowsAction(exists ? 'FirewallRemove' : 'FirewallAdd', data);
        await checkFirewall(target);
      });
    } finally {
      if (mounted) repaint(() => firewallChecking = false);
    }
  }

  Future<void> terminalMenu() async {
    final port = settings['mixed-port'] as int;
    var admin = false;
    if (Platform.isWindows) {
      final options = [
        'CMD',
        'PowerShell',
        'Windows Terminal',
        tr('Copy Commands Only', '仅复制命令'),
      ];
      final selected = await generalChoice(
        tr('Open terminal with proxy set up', '打开已配置代理的终端'),
        options,
        extra: StatefulBuilder(
          builder: (ctx, upd) => CheckboxListTile(
            value: admin,
            title: Text(tr('run as admin', '以管理员身份运行')),
            onChanged: (v) => upd(() => admin = v == true),
          ),
        ),
      );
      if (selected == null) return;
      if (selected != 3) {
        await operate(
          () => openWindowsTerminal(
            port: port,
            terminal: options[selected],
            admin: admin,
          ),
        );
        return;
      }
    }
    await copyCommands(port);
  }

  Future<void> copyCommands(int port) async {
    var choice = 2;
    if (Platform.isWindows) {
      final selected = await generalChoice(
        tr('Copy proxy setting commands', '复制代理配置命令'),
        ['CMD', 'PowerShell', tr('Custom', '自定义')],
      );
      if (selected == null) return;
      choice = selected;
    }
    final address = 'http://127.0.0.1:$port';
    String command;
    if (choice == 0) {
      command = 'set "http_proxy=$address" & set "https_proxy=$address"';
    } else if (choice == 1) {
      command = '\$Env:http_proxy="$address";\$Env:https_proxy="$address"';
    } else {
      const standard =
          'export https_proxy=http://127.0.0.1:%mixedPort%;export http_proxy=http://127.0.0.1:%mixedPort%;export all_proxy=socks5://127.0.0.1:%mixedPort%';
      final saved = await prompt(
        tr('Copy Command', '复制命令'),
        settings['proxyCommand'] ?? standard,
      );
      if (saved == null || saved.trim().isEmpty) return;
      await api.call('setting', {'key': 'proxyCommand', 'value': saved});
      final addresses = List<Json>.from(await api.call('network-interfaces'));
      command = saved
          .replaceAll('%mixedPort%', '$port')
          .replaceAllMapped(
            RegExp(r'%([^%]+)%'),
            (m) =>
                addresses
                    .where((n) => n['Name'] == m[1] && n['Family'] == 'IPv4')
                    .firstOrNull?['Address'] ??
                '',
          );
      await sync();
    }
    await Clipboard.setData(ClipboardData(text: command));
    notify(tr('Copied to clipboard', '已复制到剪贴板'));
  }

  Future<void> showInterfaces() async => operate(() async {
    final rows = List<Json>.from(await api.call('network-interfaces'));
    var family = 'IPv4';
    await showGeneralDialog<void>(
      context: nav.currentContext!,
      barrierDismissible: true,
      barrierLabel: MaterialLocalizations.of(nav.currentContext!)
          .modalBarrierDismissLabel,
      barrierColor: Colors.black26,
      transitionDuration: const Duration(milliseconds: 120),
      pageBuilder: (ctx, _, _) => StatefulBuilder(
        builder: (c, update) {
          final dark = Theme.of(c).brightness == Brightness.dark;
          final items = rows.where((r) => r['Family'] == family);
          return SafeArea(
            child: Align(
              alignment: Alignment.bottomCenter,
              child: Padding(
                padding: const EdgeInsets.only(
                  left: 170,
                  bottom: 20,
                  right: 16,
                ),
                child: Material(
                  color: dark ? const Color(0xff686675) : Colors.white,
                  elevation: 8,
                  shadowColor: Colors.black38,
                  borderRadius: BorderRadius.circular(5),
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      maxWidth: 500,
                      maxHeight: MediaQuery.sizeOf(c).height * 0.5,
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 20,
                            vertical: 12,
                          ),
                          decoration: BoxDecoration(
                            border: Border(
                              bottom: BorderSide(
                                color: Theme.of(c).dividerColor,
                              ),
                            ),
                          ),
                          child: Row(
                            children: [
                              Expanded(
                                child: Text(
                                  tr('Network Interfaces', '网络接口'),
                                  style: const TextStyle(fontSize: 16),
                                ),
                              ),
                              CfwSelect<String>(
                                value: family,
                                items: const ['IPv4', 'IPv6'],
                                label: (v) => v,
                                onChanged: (v) => update(() => family = v),
                              ),
                            ],
                          ),
                        ),
                        Flexible(
                          child: SingleChildScrollView(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 24,
                              vertical: 12,
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                for (final row in items)
                                  Padding(
                                    padding: const EdgeInsets.symmetric(
                                      vertical: 6,
                                    ),
                                    child: Row(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.center,
                                      children: [
                                        IconButton(
                                          tooltip: tr('Copy', '复制'),
                                          icon: const Icon(
                                            Icons.content_copy,
                                            size: 16,
                                          ),
                                          onPressed: () async {
                                            await Clipboard.setData(
                                              ClipboardData(
                                                text: row['Address'].toString(),
                                              ),
                                            );
                                            notify(
                                              tr(
                                                'Copied to clipboard',
                                                '已复制到剪贴板',
                                              ),
                                            );
                                          },
                                        ),
                                        Expanded(
                                          child: Column(
                                            crossAxisAlignment:
                                                CrossAxisAlignment.start,
                                            children: [
                                              Text(
                                                row['Name'],
                                                style: Theme.of(c)
                                                    .textTheme
                                                    .titleSmall,
                                              ),
                                              SelectableText(
                                                "${tr('Address:', '地址：')}   ${row['Address']}\n${tr('Netmask:', '子网掩码：')}   ${row['Mask']} (${row['Prefix']})\n${tr('MAC:', 'MAC：')}   ${row['MAC']}",
                                                style: TextStyle(
                                                  fontSize: 13,
                                                  color: row['Internal'] == true
                                                      ? const Color(0xffd44545)
                                                      : const Color(0xff13af42),
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  });

  Future<void> tapMenu() async {
    final i = await generalChoice(
      tr('TAP device management', 'TAP 设备管理'),
      [tr('Install', '安装'), tr('Remove', '移除'), tr('Customize', '自定义')],
      detail: tr(
        'An adapter named "cfw-tap" will route your data into clash.',
        '名为 cfw-tap 的虚拟网卡会将流量路由至内核。',
      ),
    );
    if (i == null) return;
    final opts = <String, dynamic>{
      'ip': '10.0.0.1',
      'subnet': '255.255.255.0',
      'gateway': '10.0.0.0',
      ...?settings['tapOptions'] as Json?,
    };
    if (i == 2) {
      final labels = [
        tr('IP Address', 'IP 地址'),
        tr('Subnet Mask', '子网掩码'),
        tr('Default Gateway', '默认网关'),
      ];
      final keys = ['ip', 'subnet', 'gateway'];
      final res = await generalFields(
        tr('TAP device', 'TAP 设备'),
        {for (var n = 0; n < 3; n++) labels[n]: opts[keys[n]]},
        hint: tr(
          'You need to reinstall the TAP device after you change these fields!',
          '修改这些参数后需要重新安装 TAP 设备才能生效。',
        ),
        validate: (v) =>
            v.values.any(
              (a) =>
                  InternetAddress.tryParse(a.toString())?.type !=
                  InternetAddressType.IPv4,
            )
            ? tr('Enter valid IPv4 addresses.', '请输入有效的 IPv4 地址。')
            : null,
      );
      if (res != null) {
        setting('tapOptions', {
          for (var n = 0; n < 3; n++) keys[n]: res[labels[n]],
        });
      }
    } else {
      await operate(() async {
        await windowsAction(i == 0 ? 'TapInstall' : 'TapRemove', opts);
        await api.call('reconcile-tap');
      });
    }
  }

  String _formatTunPreview(Json draft) {
    final buf = StringBuffer()
      ..writeln('dns:')
      ..writeln('  enable: true')
      ..writeln('  enhanced-mode: fake-ip');
    void writeList(String indent, String key, List items) {
      if (items.isEmpty) {
        buf.writeln('$indent$key: []');
      } else {
        buf.writeln('$indent$key:');
        for (final item in items) {
          buf.writeln('$indent  - $item');
        }
      }
    }

    writeList('  ', 'nameserver', draft['nameserver'] as List? ?? const []);
    writeList('  ', 'fallback', draft['fallback'] as List? ?? const []);
    writeList(
      '  ',
      'fake-ip-filter',
      draft['fake-ip-filter'] as List? ?? const [],
    );
    buf
      ..writeln('tun:')
      ..writeln('  enable: true')
      ..writeln("  stack: ${draft['stack'] ?? 'gvisor'}");
    writeList('  ', 'dns-hijack', draft['dns-hijack'] as List? ?? const []);
    buf
      ..writeln("  auto-route: ${draft['auto-route'] == true}")
      ..writeln(
        "  auto-detect-interface: ${draft['auto-detect-interface'] == true}",
      );
    if (Platform.isLinux) {
      buf.writeln("  auto-redirect: ${draft['auto-redirect'] == true}");
    }
    if (draft['auto-detect-interface'] != true &&
        (draft['interface-name'] ?? '').toString().trim().isNotEmpty) {
      buf.writeln("interface-name: ${draft['interface-name']}");
    }
    return buf.toString();
  }

  Future<void> tunDialog() async {
    final raw = await api.call('general-options') as Json;
    final lists = {
      'nameserver': tr('DNS Servers', 'DNS 服务器'),
      'fallback': tr('Fallback DNS Servers', '备用 DNS 服务器'),
      'fake-ip-filter': tr('Fake IP Filter', 'Fake IP 过滤'),
      'dns-hijack': tr('DNS Hijacks', 'DNS 劫持'),
    };
    var draft = Json.from(raw);
    var resets = 0;
    for (final k in lists.keys) {
      draft[k] = List<String>.from(draft[k] as List? ?? const []);
    }
    final inputs = {for (final k in lists.keys) k: TextEditingController()};
    final saved = await showDialog<Json>(
      context: nav.currentContext!,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, refresh) {
          final screen = MediaQuery.sizeOf(ctx);
          final theme = Theme.of(ctx);
          Widget flip(String key, String label) => Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Row(
              children: [
                Expanded(child: Text(label)),
                toggleControl(
                  draft[key] == true,
                  () => refresh(() => draft[key] = draft[key] != true),
                ),
              ],
            ),
          );
          Widget listEditor(String key, String title) {
            final entries = List<String>.from(draft[key] as List);
            final ctl = inputs[key]!;
            void addEntry() {
              final value = ctl.text.trim();
              if (value.isEmpty) return;
              refresh(() {
                entries.add(value);
                draft[key] = entries;
                ctl.clear();
              });
            }

            return Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    children: [
                      for (final (idx, item) in entries.indexed)
                        Chip(
                          label: Text(
                            item,
                            style: const TextStyle(fontSize: 12),
                          ),
                          materialTapTargetSize:
                              MaterialTapTargetSize.shrinkWrap,
                          visualDensity: VisualDensity.compact,
                          onDeleted: () => refresh(() {
                            entries.removeAt(idx);
                            draft[key] = entries;
                          }),
                        ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: ctl,
                          style: const TextStyle(fontSize: 13),
                          decoration: InputDecoration(
                            isDense: true,
                            hintText: tr('Add entry', '添加条目'),
                            contentPadding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 6,
                            ),
                            border: const OutlineInputBorder(),
                          ),
                          onSubmitted: (_) => addEntry(),
                        ),
                      ),
                      IconButton(
                        tooltip: tr('Add', '添加'),
                        icon: const Icon(Icons.add, size: 18),
                        onPressed: addEntry,
                      ),
                    ],
                  ),
                ],
              ),
            );
          }

          return AlertDialog(
            title: Text(tr('TUN Mode Settings', 'TUN 模式设置')),
            content: SizedBox(
              width: (screen.width - 140).clamp(620.0, 920.0),
              height: (screen.height - 140).clamp(380.0, 560.0),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(
                    flex: 5,
                    child: Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        border: Border.all(color: theme.dividerColor),
                        borderRadius: BorderRadius.circular(3),
                      ),
                      child: SingleChildScrollView(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            for (final e in lists.entries)
                              listEditor(e.key, e.value),
                            Row(
                              children: [
                                Text(tr('TUN Stack', 'TUN 协议栈')),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: CfwSelect<String>(
                                    value: draft['stack'] ?? 'gvisor',
                                    items: const ['gvisor', 'system', 'mixed'],
                                    label: (v) => v,
                                    onChanged: (v) =>
                                        refresh(() => draft['stack'] = v),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 6),
                            flip(
                              'auto-detect-interface',
                              tr('Auto Detect Interface', '自动检测接口'),
                            ),
                            if (draft['auto-detect-interface'] != true)
                              TextFormField(
                                key: ValueKey('iface-$resets'),
                                initialValue: (draft['interface-name'] ?? '')
                                    .toString(),
                                decoration: InputDecoration(
                                  labelText: tr('Interface Name', '接口名称'),
                                  isDense: true,
                                ),
                                onChanged: (s) => refresh(
                                  () => draft['interface-name'] = s.trim(),
                                ),
                              ),
                            if (Platform.isLinux) ...[
                              flip('auto-redirect', tr('Auto Redir', '自动重定向')),
                              if (draft['auto-redirect'] == true)
                                flip(
                                  'auto-route',
                                  tr('Auto Route(Auto Redir)', '自动路由（自动重定向）'),
                                ),
                            ],
                          ],
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    flex: 4,
                    child: Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        border: Border.all(color: theme.dividerColor),
                        borderRadius: BorderRadius.circular(3),
                      ),
                      child: SingleChildScrollView(
                        child: SelectableText(
                          _formatTunPreview(draft),
                          style: const TextStyle(
                            fontFamily: 'monospace',
                            fontSize: 12.5,
                            height: 1.4,
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () async {
                  final defaults = await api.call('general-options', {
                    'key': 'defaults',
                  }) as Json;
                  if (ctx.mounted) {
                    refresh(() {
                      draft = defaults;
                      resets++;
                      for (final k in lists.keys) {
                        draft[k] = List<String>.from(
                          draft[k] as List? ?? const [],
                        );
                      }
                    });
                  }
                },
                child: Text(tr('Reset', '重置')),
              ),
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: Text(tr('Cancel', '取消')),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(ctx, draft),
                child: Text(tr('Save', '保存')),
              ),
            ],
          );
        },
      ),
    );
    for (final ctl in inputs.values) {
      ctl.dispose();
    }
    if (saved != null) setting('tunOptions', saved);
  }

  Future<void> geoDialog() async {
    final options = await api.call('geo-options') as Json;
    final key = tr('MaxMind User License Key', 'MaxMind 授权密钥');
    final data = await generalFields(
      tr('Update GeoIP database', '更新 GeoIP 数据库'),
      {
        key: options['license'] ?? '',
        'URL': options['url'] ?? 'https://github.com/MetaCubeX/meta-rules-dat/releases/download/latest/country.mmdb',
      },
      hint: tr('Input fields are alternative', '填写任意一项即可'),
      hidden: {key},
    );
    if (data == null) return;
    repaint(() => geoProgress = 0);
    try {
      await operate(
        () => api.call('update-mmdb', {
          'url': data['URL'],
          'text': data[key],
          'choice': 'progress',
        }),
      );
    } finally {
      if (mounted) repaint(() => geoProgress = null);
    }
  }

  Future<void> editMixin() async {
    final js = settings['mixinType'] == 'JavaScript',
        key = js ? 'mixinJsText' : 'mixin';
    final text = await editDocument(
      js ? 'Mixin JavaScript' : tr('Mixin YAML', '混合配置 YAML'),
      settings[key] ?? '',
      js ? 'js' : 'yaml',
      internal: true,
    );
    if (text != null) setting(key, text);
  }

  Future<void> relaunch() async {
    if (exiting) return;
    await windowManager.hide();
    await api.stop();
    await Process.start(
      Platform.resolvedExecutable,
      [],
      mode: ProcessStartMode.detached,
    );
    await exitClient();
  }

  Future<void> clientVersion() async {
    if (state['newClient'] != null) {
      final i = await generalChoice(tr('New version available', '发现新版本'), [
        tr('Open Downloads', '打开下载目录'),
        tr('Cancel', '取消'),
      ], detail: state['newClient'].toString());
      if (i == 0) await operate(() => api.call('open-downloads'));
    } else {
      await generalChoice(tr('Clash for Windows', 'Clash for Windows'), [
        tr('Close', '关闭'),
      ], detail: tr('The current version is up to date.', '当前已是最新版本。'));
    }
  }
}

enum _BackupExportMode { plain, passphrase, recipient }

class _BackupExportDialog extends StatefulWidget {
  const _BackupExportDialog({required this.tr});
  final String Function(String en, String zh) tr;

  @override
  State<_BackupExportDialog> createState() => _BackupExportDialogState();
}

class _BackupExportDialogState extends State<_BackupExportDialog> {
  _BackupExportMode _mode = _BackupExportMode.plain;
  final _passphrase = TextEditingController();
  final _confirm = TextEditingController();
  final _recipient = TextEditingController();
  String? _error;

  @override
  void dispose() {
    _passphrase.clear();
    _passphrase.dispose();
    _confirm.clear();
    _confirm.dispose();
    _recipient.clear();
    _recipient.dispose();
    super.dispose();
  }

  void _submit() {
    final tr = widget.tr;
    switch (_mode) {
      case _BackupExportMode.plain:
        Navigator.pop(context, <String, dynamic>{});
      case _BackupExportMode.passphrase:
        final pass = _passphrase.text;
        if (pass.isEmpty) {
          setState(() => _error = tr('Enter a passphrase', '请输入口令'));
          return;
        }
        if (_confirm.text != pass) {
          setState(() => _error = tr('Passphrases do not match', '两次输入的口令不一致'));
          return;
        }
        Navigator.pop(context, <String, dynamic>{'passphrase': pass});
      case _BackupExportMode.recipient:
        final rec = _recipient.text.trim();
        if (rec.isEmpty) {
          setState(
            () => _error = tr('Enter a recipient public key', '请输入接收方公钥'),
          );
          return;
        }
        if (!rec.startsWith('age1')) {
          setState(
            () => _error = tr(
              'Recipient must start with age1pq1... or age1...',
              '接收方公钥须以 age1pq1... 或 age1... 开头',
            ),
          );
          return;
        }
        Navigator.pop(context, <String, dynamic>{'recipient': rec});
    }
  }

  @override
  Widget build(BuildContext context) {
    final tr = widget.tr;
    return AlertDialog(
      title: Text(tr('Export backup', '导出备份')),
      content: SizedBox(
        width: 400,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              RadioGroup<_BackupExportMode>(
                groupValue: _mode,
                onChanged: (v) {
                  if (v != null) {
                    setState(() {
                      _mode = v;
                      _error = null;
                    });
                  }
                },
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    RadioListTile<_BackupExportMode>(
                      value: _BackupExportMode.plain,
                      title: Text(tr('Plain .zip (default)', '明文 .zip（默认）')),
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                    ),
                    RadioListTile<_BackupExportMode>(
                      value: _BackupExportMode.passphrase,
                      title: Text(tr('Passphrase (scrypt)', '口令加密 (scrypt)')),
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                    ),
                    RadioListTile<_BackupExportMode>(
                      value: _BackupExportMode.recipient,
                      title: Text(
                        tr(
                          'Post-Quantum Recipient (age1pq1...)',
                          '后量子公钥 (age1pq1...)',
                        ),
                      ),
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                    ),
                  ],
                ),
              ),
              if (_mode == _BackupExportMode.passphrase) ...[
                const SizedBox(height: 8),
                TextField(
                  controller: _passphrase,
                  obscureText: true,
                  autocorrect: false,
                  enableSuggestions: false,
                  autofocus: true,
                  decoration: InputDecoration(
                    labelText: tr('Passphrase', '口令'),
                  ),
                  onSubmitted: (_) => _submit(),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: _confirm,
                  obscureText: true,
                  autocorrect: false,
                  enableSuggestions: false,
                  decoration: InputDecoration(
                    labelText: tr('Confirm passphrase', '确认口令'),
                  ),
                  onSubmitted: (_) => _submit(),
                ),
              ],
              if (_mode == _BackupExportMode.recipient) ...[
                const SizedBox(height: 8),
                TextField(
                  controller: _recipient,
                  autocorrect: false,
                  enableSuggestions: false,
                  autofocus: true,
                  decoration: InputDecoration(
                    labelText: tr('Recipient public key', '接收方公钥'),
                    hintText: 'age1pq1...',
                  ),
                  onSubmitted: (_) => _submit(),
                ),
              ],
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 10),
                  child: Text(
                    _error!,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(tr('Cancel', '取消')),
        ),
        TextButton(onPressed: _submit, child: Text(tr('Export', '导出'))),
      ],
    );
  }
}

enum _BackupImportMode { passphrase, identity }

class _BackupImportDialog extends StatefulWidget {
  const _BackupImportDialog({required this.tr});
  final String Function(String en, String zh) tr;

  @override
  State<_BackupImportDialog> createState() => _BackupImportDialogState();
}

class _BackupImportDialogState extends State<_BackupImportDialog> {
  _BackupImportMode _mode = _BackupImportMode.passphrase;
  final _passphrase = TextEditingController();
  final _identity = TextEditingController();
  String? _error;

  @override
  void dispose() {
    _passphrase.clear();
    _passphrase.dispose();
    _identity.clear();
    _identity.dispose();
    super.dispose();
  }

  void _submit() {
    final tr = widget.tr;
    switch (_mode) {
      case _BackupImportMode.passphrase:
        final pass = _passphrase.text;
        if (pass.isEmpty) {
          setState(() => _error = tr('Enter the backup passphrase', '请输入备份口令'));
          return;
        }
        Navigator.pop(context, <String, dynamic>{'passphrase': pass});
      case _BackupImportMode.identity:
        final id = _identity.text.trim();
        if (id.isEmpty) {
          setState(() => _error = tr('Enter a private identity key', '请输入私钥'));
          return;
        }
        Navigator.pop(context, <String, dynamic>{'identity': id});
    }
  }

  @override
  Widget build(BuildContext context) {
    final tr = widget.tr;
    return AlertDialog(
      title: Text(tr('Import encrypted backup', '导入加密备份')),
      content: SizedBox(
        width: 400,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                tr(
                  'Restore replaces the current settings, subscription catalog and profile files with the backup contents.',
                  '恢复备份会用备份内容覆盖当前设置、订阅目录与配置文件。',
                ),
              ),
              const SizedBox(height: 8),
              RadioGroup<_BackupImportMode>(
                groupValue: _mode,
                onChanged: (v) {
                  if (v != null) {
                    setState(() {
                      _mode = v;
                      _error = null;
                    });
                  }
                },
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    RadioListTile<_BackupImportMode>(
                      value: _BackupImportMode.passphrase,
                      title: Text(tr('Passphrase (scrypt)', '口令解密 (scrypt)')),
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                    ),
                    RadioListTile<_BackupImportMode>(
                      value: _BackupImportMode.identity,
                      title: Text(
                        tr(
                          'Private Identity (AGE-SECRET-KEY-...)',
                          '私钥解密 (AGE-SECRET-KEY-...)',
                        ),
                      ),
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 8),
              if (_mode == _BackupImportMode.passphrase)
                TextField(
                  controller: _passphrase,
                  obscureText: true,
                  autocorrect: false,
                  enableSuggestions: false,
                  autofocus: true,
                  decoration: InputDecoration(
                    labelText: tr('Passphrase', '口令'),
                  ),
                  onSubmitted: (_) => _submit(),
                )
              else
                TextField(
                  controller: _identity,
                  obscureText: true,
                  autocorrect: false,
                  enableSuggestions: false,
                  autofocus: true,
                  decoration: InputDecoration(
                    labelText: tr('Private identity key', '私钥'),
                    hintText: 'AGE-SECRET-KEY-PQ-1... / AGE-SECRET-KEY-1...',
                  ),
                  onSubmitted: (_) => _submit(),
                ),
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 10),
                  child: Text(
                    _error!,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(tr('Cancel', '取消')),
        ),
        TextButton(onPressed: _submit, child: Text(tr('Restore', '恢复'))),
      ],
    );
  }
}
