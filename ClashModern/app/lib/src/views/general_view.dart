import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../core/app_state.dart';
import '../core/build_info.dart';
import '../core/models.dart';
import '../core/protocol.dart';
import '../core/allow_lan_gate.dart';
import '../core/tun_gate.dart';
import '../i18n/strings.dart';
import '../theme/theme.dart';
import '../widgets/cm_widgets.dart';
import 'core_tools_dialogs.dart';

class GeneralView extends StatelessWidget {
  const GeneralView({super.key, required this.app});

  final AppState app;

  @override
  Widget build(BuildContext context) {
    final s = S(app.zh);
    final tokens = CmTokens.of(context);
    final settings = app.settings;
    final state = app.state;
    final version = app.coreVersion;
    final randomPort = settings['randomMixedPort'] == true;
    final level = (settings['log-level'] ?? 'info').toString();
    final tunEnabled = settings['tun']?['enable'] == true;
    final service = app.serviceHealthy && app.connected;
    final needUpdate = state['serviceNeedUpdate'] == true;

    return LayoutBuilder(
      builder: (ctx, box) {
        final compact = box.maxWidth < CmTheme.mobileBreakpoint;
        final hPad = compact ? 14.0 : 24.0;
        final bottomPad = 24.0 + MediaQuery.paddingOf(context).bottom;

        return Column(
          children: [
            if (!compact)
              CmPageHeader(
                horizontalPadding: hPad,
                child: Row(
                  children: [
                    const CmBrandMark(size: 40),
                    const SizedBox(width: 16),
                    // Original CFW header: logo + name with the app version
                    // right under it, no status chips.
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          'ModernSparkle',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 24,
                            fontWeight: FontWeight.w500,
                            color: tokens.inkPrimary,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          BuildInfo.displayVersion,
                          style: CmTheme.tabular(
                            TextStyle(fontSize: 12, color: tokens.inkMuted),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            Expanded(
              child: ListView(
                padding: EdgeInsets.fromLTRB(hPad, 14, hPad, bottomPad),
                children: [
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (app.isAndroid) ...[
                        _AndroidTunnelCard(app: app, s: s),
                        const SizedBox(height: 12),
                      ],
                      CmSurface(
                        child: Column(
                          children: [
                            _GeneralRow(
                              label: s.t('Port', '端口'),
                              compact: compact,
                              tools: [
                                if (!app.isAndroid)
                                  _ToolIcon(
                                    icon: Icons.terminal,
                                    tooltip: app.isWindows
                                        ? s.t(
                                            'Open terminal with proxy set up',
                                            '打开已配置代理的终端',
                                          )
                                        : s.t('Copy proxy commands', '复制代理命令'),
                                    onPressed: () => _terminalMenu(ctx, s),
                                  ),
                                _ToolIcon(
                                  icon: randomPort
                                      ? Icons.sync
                                      : Icons.sync_disabled,
                                  tooltip: s.t('Random mixed port', '随机混合端口'),
                                  color: randomPort
                                      ? tokens.accentSignal
                                      : tokens.inkMuted,
                                  onPressed: () => app.setSetting(
                                    'randomMixedPort',
                                    !randomPort,
                                  ),
                                ),
                              ],
                              trailing: _LinkValue(
                                text: '${settings['mixed-port'] ?? '7890'}',
                                tabular: true,
                                onTap: () => _editPort(ctx, s),
                              ),
                            ),
                            const Divider(height: 1),
                            if (app.isAndroid)
                              _GeneralRow(
                                label: s.t('Per-App Proxy', '分应用代理'),
                                compact: compact,
                                trailing: _LinkValue(
                                  text: _accessLabel(s),
                                  onTap: () => _editAccessControl(ctx, s),
                                ),
                              ),
                            if (app.isAndroid) const Divider(height: 1),
                            if (app.isAndroid)
                              _GeneralRow(
                                label: s.t('Bypass Private Network', '绕过私有网络'),
                                compact: compact,
                                trailing: CmSwitch(
                                  label: s.t(
                                    'Bypass Private Network',
                                    '绕过私有网络',
                                  ),
                                  compact: !compact,
                                  value:
                                      settings['androidBypassPrivateNetwork'] ==
                                      true,
                                  onChanged: app.busy
                                      ? null
                                      : () => unawaited(
                                          app.setAndroidNetworkSetting(
                                            'androidBypassPrivateNetwork',
                                            settings['androidBypassPrivateNetwork'] !=
                                                true,
                                          ),
                                        ),
                                ),
                              ),
                            if (app.isAndroid) const Divider(height: 1),
                            if (app.isAndroid)
                              _GeneralRow(
                                label: s.t('Allow Bypass', '允许绕过'),
                                compact: compact,
                                trailing: CmSwitch(
                                  label: s.t('Allow Bypass', '允许绕过'),
                                  compact: !compact,
                                  value: settings['androidAllowBypass'] == true,
                                  onChanged: app.busy
                                      ? null
                                      : () => unawaited(
                                          app.setAndroidNetworkSetting(
                                            'androidAllowBypass',
                                            settings['androidAllowBypass'] !=
                                                true,
                                          ),
                                        ),
                                ),
                              ),
                            if (app.isAndroid) const Divider(height: 1),
                            if (app.isAndroid)
                              _GeneralRow(
                                label: s.t('VPN HTTP proxy', 'VPN HTTP 代理'),
                                compact: compact,
                                trailing: CmSwitch(
                                  label: s.t('VPN HTTP proxy', 'VPN HTTP 代理'),
                                  compact: !compact,
                                  value: settings['androidSystemProxy'] == true,
                                  onChanged: app.busy
                                      ? null
                                      : () => unawaited(
                                          app.setAndroidNetworkSetting(
                                            'androidSystemProxy',
                                            settings['androidSystemProxy'] !=
                                                true,
                                          ),
                                        ),
                                ),
                              ),
                            if (app.isAndroid) const Divider(height: 1),
                            if (app.isAndroid)
                              _GeneralRow(
                                label: s.t('Dynamic color', '动态取色'),
                                compact: compact,
                                trailing: CmSwitch(
                                  label: s.t('Dynamic color', '动态取色'),
                                  compact: !compact,
                                  value:
                                      settings['androidDynamicColor'] != false,
                                  onChanged: app.busy
                                      ? null
                                      : () => app.setSetting(
                                          'androidDynamicColor',
                                          settings['androidDynamicColor'] ==
                                              false,
                                        ),
                                ),
                              ),
                            if (app.isAndroid) const Divider(height: 1),
                            _GeneralRow(
                              label: s.t('Allow LAN', '允许局域网连接'),
                              compact: compact,
                              tools: [
                                _ToolIcon(
                                  icon: Icons.device_hub,
                                  tooltip: s.t('Network Interfaces', '网络接口'),
                                  onPressed: () =>
                                      showNetworkInterfacesDialog(ctx, app),
                                ),
                              ],
                              trailing: CmSwitch(
                                label: s.t('Allow LAN', '允许局域网连接'),
                                compact: !compact,
                                value: settings['allow-lan'] == true,
                                onChanged: app.busy
                                    ? null
                                    : () {
                                        unawaited(() async {
                                          final current =
                                              settings['allow-lan'] == true;
                                          final next = !current;
                                          if (shouldConfirmAllowLanEnable(
                                            next: next,
                                            current: current,
                                          )) {
                                            final ok = await showCmConfirm(
                                              ctx,
                                              title: s.t(
                                                'Allow LAN',
                                                '允许局域网连接',
                                              ),
                                              message: s.t(
                                                'Allow LAN exposes the mixed port on non-loopback interfaces. Continue?',
                                                '允许局域网会把混合端口暴露到非回环网卡。是否继续？',
                                              ),
                                              confirmLabel: s.t(
                                                'Allow',
                                                '允许',
                                              ),
                                              cancelLabel: s.t(
                                                'Cancel',
                                                '取消',
                                              ),
                                            );
                                            if (!ok) return;
                                          }
                                          app.setSetting('allow-lan', next);
                                        }());
                                      },
                              ),
                            ),
                            const Divider(height: 1),
                            _GeneralRow(
                              label: s.t('Log Level', '日志级别'),
                              compact: compact,
                              trailing: _LinkValue(
                                text: s.optionLabel(level),
                                onTap: () => _chooseLogLevel(ctx, s),
                              ),
                            ),
                            const Divider(height: 1),
                            _GeneralRow(
                              label: 'IPv6',
                              compact: compact,
                              trailing: CmSwitch(
                                label: 'IPv6',
                                compact: !compact,
                                value: settings['ipv6'] == true,
                                onChanged: app.busy
                                    ? null
                                    : () => app.setSetting(
                                        'ipv6',
                                        settings['ipv6'] != true,
                                      ),
                              ),
                            ),
                            const Divider(height: 1),
                            _GeneralRow(
                              label: s.t('Clash Core', 'Clash 内核'),
                              compact: compact,
                              // The core tools live in the Core page on
                              // Android; three icons beside the version
                              // truncate the value on a narrow screen.
                              tools: app.isAndroid
                                  ? const []
                                  : [
                                      _ToolIcon(
                                        icon: Icons.memory,
                                        tooltip: s.t(
                                          'Preview runtime configuration',
                                          '预览提交给内核的配置',
                                        ),
                                        onPressed: () =>
                                            showPreviewConfigDialog(ctx, app),
                                      ),
                                      _ToolIcon(
                                        icon: Icons.dns,
                                        tooltip: s.t('DNS Query', 'DNS 查询'),
                                        onPressed: () =>
                                            showDnsQueryDialog(ctx, app),
                                      ),
                                      _ToolIcon(
                                        icon: Icons.play_arrow,
                                        tooltip: s.t('Script Test', '脚本测试'),
                                        onPressed: () =>
                                            showScriptTestDialog(ctx, app),
                                      ),
                                      if (app.isWindows)
                                        _FirewallToolIcon(app: app, s: s),
                                    ],
                              trailing: _LinkValue(
                                text: version.isEmpty
                                    ? 'Mihomo'
                                    : 'Mihomo $version',
                                tabular: true,
                                onTap: () =>
                                    app.operate(() => app.core.dashboard()),
                              ),
                            ),
                            const Divider(height: 1),
                            _GeneralRow(
                              label: s.t('Home Directory', '主目录'),
                              compact: compact,
                              trailing: _LinkValue(
                                text: app.isAndroid
                                    ? (state['home'] ?? 'clashmodern')
                                          .toString()
                                          .split('/')
                                          .last
                                    : s.t('Open Folder', '打开目录'),
                                onTap: app.isAndroid
                                    ? () async {
                                        await Clipboard.setData(
                                          ClipboardData(
                                            text: (state['home'] ?? '')
                                                .toString(),
                                          ),
                                        );
                                        app.notify(
                                          s.t('Copied to clipboard', '已复制到剪贴板'),
                                        );
                                      }
                                    : () => app.operate(
                                        () => app.core.openFolder(),
                                      ),
                              ),
                            ),
                            if (!app.isWindows) ...[
                              const Divider(height: 1),
                              _GeneralRow(
                                label: s.t('GeoIP Database', 'GeoIP 数据库'),
                                compact: compact,
                                trailing: _LinkValue(
                                  text: app.geoProgress == 100
                                      ? s.t('Restarting core…', '正在重启内核…')
                                      : app.geoProgress != null
                                      ? '${s.t('Updating', '正在更新')} (${app.geoProgress}%)'
                                      : ((state['geoModified'] as num?) ?? 0) >
                                            0
                                      ? formatTimestamp(
                                          state['geoModified'] as num,
                                        ).substring(0, 16)
                                      : s.t('Update', '更新'),
                                  tabular: true,
                                  onTap: () => _editGeo(ctx, s),
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                      const SizedBox(height: 12),
                      CmSurface(
                        child: Column(
                          children: [
                            if (app.isLinux) ...[
                              Padding(
                                padding: EdgeInsets.fromLTRB(
                                  compact ? 14 : 18,
                                  10,
                                  compact ? 14 : 18,
                                  4,
                                ),
                                child: Row(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Icon(
                                      Icons.info_outline,
                                      size: 16,
                                      color: tokens.inkMuted,
                                    ),
                                    const SizedBox(width: 8),
                                    Expanded(
                                      child: Text(
                                        s.t(
                                          'On Linux/WSL, Service Mode needs a systemd user session (loginctl enable-linger when headless). TUN may require cap_net_admin or service mode.',
                                          'Linux/WSL 下服务模式需要 systemd 用户会话（无头环境请 loginctl enable-linger）。TUN 可能需要 cap_net_admin 或服务模式。',
                                        ),
                                        style: TextStyle(
                                          fontSize: 12,
                                          height: 1.35,
                                          color: tokens.inkMuted,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              const Divider(height: 1),
                            ],
                            if (!app.isAndroid) ...[
                              _GeneralRow(
                                label: s.t('Service Mode', '服务模式'),
                                compact: compact,
                                tools: [
                                  Padding(
                                    padding: const EdgeInsets.only(left: 4),
                                    child: CmPillBadge(
                                      label: !service
                                          ? s.t('Inactive', '未运行')
                                          : needUpdate
                                          ? s.t('Update', '需更新')
                                          : s.t('Active', '运行中'),
                                      color: !service
                                          ? tokens.inkMuted
                                          : needUpdate
                                          ? tokens.caution
                                          : tokens.accentSignal,
                                    ),
                                  ),
                                ],
                                trailing: _LinkValue(
                                  text: s.t('Manage', '管理'),
                                  onTap: () => _manageService(
                                    ctx,
                                    s,
                                    service,
                                    needUpdate,
                                  ),
                                ),
                              ),
                            ],
                            if (!app.isAndroid) ...[
                              const Divider(height: 1),
                              _GeneralRow(
                                label: s.t('TUN Mode', 'TUN 模式'),
                                compact: compact,
                                tools: [
                                  _ToolIcon(
                                    icon: Icons.settings_outlined,
                                    tooltip: s.t(
                                      'TUN Mode Settings',
                                      'TUN 模式设置',
                                    ),
                                    onPressed: () =>
                                        showTunSettingsDialog(ctx, app),
                                  ),
                                ],
                                trailing: CmSwitch(
                                  label: s.t('TUN Mode', 'TUN 模式'),
                                  compact: !compact,
                                  value: tunEnabled,
                                  onChanged: app.busy
                                      ? null
                                      : () {
                                          if (!tunEnabled &&
                                              !canTurnTunOn(
                                                serviceHealthy: service,
                                                android: app.isAndroid,
                                              )) {
                                            app.notify(
                                              s.t(
                                                'To enable this mode, please install Service Mode first!',
                                                '启用此模式前，请先安装服务模式。',
                                              ),
                                            );
                                            return;
                                          }
                                          app.setSetting('tun', {
                                            ...?settings['tun'] as Json?,
                                            'enable': !tunEnabled,
                                          });
                                        },
                                ),
                              ),
                            ],
                            if (!app.isAndroid) const Divider(height: 1),
                            _GeneralRow(
                              label: s.t('Mixin', '混合配置'),
                              compact: compact,
                              tools: [
                                _ToolIcon(
                                  icon: Icons.code,
                                  tooltip: s.t('Edit Mixin content', '编辑混合配置'),
                                  onPressed: () => _editMixin(ctx, s),
                                ),
                              ],
                              trailing: CmSwitch(
                                label: s.t('Mixin', '混合配置'),
                                compact: !compact,
                                value: settings['mixinEnabled'] == true,
                                onChanged: app.busy
                                    ? null
                                    : () => app.setSetting(
                                        'mixinEnabled',
                                        settings['mixinEnabled'] != true,
                                      ),
                              ),
                            ),
                            if (!app.isAndroid) ...[
                              const Divider(height: 1),
                              _GeneralRow(
                                label: s.t('System Proxy', '系统代理'),
                                compact: compact,
                                trailing: CmSwitch(
                                  label: s.t('System Proxy', '系统代理'),
                                  compact: !compact,
                                  value: app.systemProxy,
                                  onChanged: app.busy
                                      ? null
                                      : () => app.setSystemProxy(
                                          !app.systemProxy,
                                        ),
                                ),
                              ),
                              const Divider(height: 1),
                              _GeneralRow(
                                label: app.isWindows
                                    ? s.t('Start with Windows', '随 Windows 启动')
                                    : s.t('Start with Linux', '随 Linux 启动'),
                                compact: compact,
                                trailing: CmSwitch(
                                  label: s.t('Auto Launch', '开机自启'),
                                  compact: !compact,
                                  value: settings['autoLaunch'] == true,
                                  onChanged: app.busy
                                      ? null
                                      : () => app.setSetting(
                                          'autoLaunch',
                                          settings['autoLaunch'] != true,
                                        ),
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                      if (app.isAndroid) ...[
                        const SizedBox(height: 12),
                        CmSurface(
                          child: Column(
                            children: [
                              _GeneralRow(
                                label: s.t('TUN Stack', 'TUN 协议栈'),
                                compact: compact,
                                trailing: _LinkValue(
                                  text: _tunStackLabel(s),
                                  onTap: () => _chooseTunStack(ctx, s),
                                ),
                              ),
                              const Divider(height: 1),
                              _GeneralRow(
                                label: s.t('Unified Delay', '统一延迟'),
                                compact: compact,
                                trailing: CmSwitch(
                                  label: s.t('Unified Delay', '统一延迟'),
                                  compact: !compact,
                                  value: settings['unified-delay'] == true,
                                  onChanged: app.busy
                                      ? null
                                      : () => app.setSetting(
                                          'unified-delay',
                                          settings['unified-delay'] != true,
                                        ),
                                ),
                              ),
                              const Divider(height: 1),
                              _GeneralRow(
                                label: s.t('TCP Concurrent', 'TCP 并发'),
                                compact: compact,
                                trailing: CmSwitch(
                                  label: s.t('TCP Concurrent', 'TCP 并发'),
                                  compact: !compact,
                                  value: settings['tcp-concurrent'] == true,
                                  onChanged: app.busy
                                      ? null
                                      : () => app.setSetting(
                                          'tcp-concurrent',
                                          settings['tcp-concurrent'] != true,
                                        ),
                                ),
                              ),
                              const Divider(height: 1),
                              _GeneralRow(
                                label: s.t('Geodata Mode', 'GeoData 模式'),
                                compact: compact,
                                trailing: CmSwitch(
                                  label: s.t('Geodata Mode', 'GeoData 模式'),
                                  compact: !compact,
                                  value: settings['geodata-mode'] == true,
                                  onChanged: app.busy
                                      ? null
                                      : () => app.setSetting(
                                          'geodata-mode',
                                          settings['geodata-mode'] != true,
                                        ),
                                ),
                              ),
                              const Divider(height: 1),
                              _GeneralRow(
                                label: s.t('Find Process Mode', '进程查找模式'),
                                compact: compact,
                                trailing: _LinkValue(
                                  text: _findProcessLabel(s),
                                  onTap: () => _chooseFindProcessMode(ctx, s),
                                ),
                              ),
                              const Divider(height: 1),
                              _GeneralRow(
                                label: s.t('Sniffer (YAML)', '域嗅探 (YAML)'),
                                compact: compact,
                                trailing: _LinkValue(
                                  text: s.t('Edit', '编辑'),
                                  onTap: () => _editYamlDocument(
                                    ctx,
                                    s,
                                    s.t('Sniffer (YAML)', '域嗅探 (YAML)'),
                                    'sniffer-text',
                                    hint: 'sniff:\n  HTTP:\n    ports: [80, 8080]',
                                  ),
                                ),
                              ),
                              const Divider(height: 1),
                              _GeneralRow(
                                label: s.t(
                                  'DNS Override (YAML)',
                                  'DNS 覆写 (YAML)',
                                ),
                                compact: compact,
                                trailing: _LinkValue(
                                  text: s.t('Edit', '编辑'),
                                  onTap: () => _editYamlDocument(
                                    ctx,
                                    s,
                                    s.t('DNS Override (YAML)', 'DNS 覆写 (YAML)'),
                                    'override-dns-text',
                                  ),
                                ),
                              ),
                              const Divider(height: 1),
                              _GeneralRow(
                                label: s.t(
                                  'Rules Override (YAML)',
                                  '规则覆写 (YAML)',
                                ),
                                compact: compact,
                                trailing: _LinkValue(
                                  text: s.t('Edit', '编辑'),
                                  onTap: () => _editYamlDocument(
                                    ctx,
                                    s,
                                    s.t('Rules Override (YAML)', '规则覆写 (YAML)'),
                                    'override-rules-text',
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                      if (app.isWindows) ...[
                        const SizedBox(height: 12),
                        CmSurface(
                          child: Column(
                            children: [
                              _GeneralRow(
                                label: s.t('UWP Loopback', 'UWP 回环'),
                                compact: compact,
                                trailing: _LinkValue(
                                  text: s.t('Launch Helper', '启动助手'),
                                  onTap: () => app.operate(() async {
                                    final exe =
                                        File(Platform.resolvedExecutable)
                                            .parent
                                            .uri
                                            .resolve(
                                              'native/EnableLoopback.exe',
                                            )
                                            .toFilePath();
                                    if (File(exe).existsSync()) {
                                      await Process.start('explorer.exe', [
                                        exe,
                                      ], mode: ProcessStartMode.detached);
                                    } else {
                                      app.notify(
                                        s.t(
                                          'EnableLoopback.exe not found',
                                          '未找到 EnableLoopback.exe',
                                        ),
                                      );
                                    }
                                  }),
                                ),
                              ),
                              const Divider(height: 1),
                              _GeneralRow(
                                label: s.t('TAP Device', 'TAP 设备'),
                                compact: compact,
                                trailing: _LinkValue(
                                  text: s.t('Manage', '管理'),
                                  onTap: () => _tapDialog(ctx, s),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                      const SizedBox(height: 12),
                      CmSurface(
                        child: Column(
                          children: [
                            _GeneralRow(
                              label: s.t('Backup', '备份'),
                              compact: compact,
                              tools: [
                                Padding(
                                  padding: const EdgeInsets.only(left: 4),
                                  child: CmPillBadge(
                                    label: s.t(
                                      'settings + profiles',
                                      '设置 + 订阅',
                                    ),
                                    color: tokens.inkMuted,
                                  ),
                                ),
                              ],
                              trailing: CmActionButton(
                                label: s.t('Create', '创建'),
                                compact: true,
                                onPressed: app.busy
                                    ? null
                                    : () => unawaited(() async {
                                        final opts =
                                            await _showBackupExportDialog(
                                              ctx,
                                              s,
                                            );
                                        if (opts == null) return;
                                        try {
                                          final path = await app.backupExport(
                                            passphrase: opts.passphrase,
                                            recipient: opts.recipient,
                                          );
                                          if (path.isEmpty) return;
                                          if (app.isAndroid) {
                                            await app.vpn.shareBackup(path);
                                          }
                                          app.notify(path);
                                        } catch (e) {
                                          app.notify(e.toString());
                                        }
                                      }()),
                              ),
                            ),
                            const Divider(height: 1),
                            _GeneralRow(
                              label: s.t('Restore', '恢复'),
                              compact: compact,
                              trailing: CmActionButton(
                                label: s.t('Choose', '选择'),
                                compact: true,
                                onPressed: app.busy
                                    ? null
                                    : () => unawaited(() async {
                                        final ok = await showCmConfirm(
                                          ctx,
                                          message: s.t(
                                            'Restore replaces the current settings, subscription catalog and profile files with the backup contents. Continue?',
                                            '恢复会用备份内容替换当前设置、订阅目录和配置文件。继续吗？',
                                          ),
                                          title: s.t('Restore', '恢复'),
                                          confirmLabel: s.t('Restore', '恢复'),
                                          cancelLabel: s.t('Cancel', '取消'),
                                          danger: true,
                                        );
                                        if (!ok) return;
                                        try {
                                          final path = await app.shell
                                              .pickAnyFile();
                                          if (path == null) return;
                                          String? passphrase;
                                          String? identity;
                                          if (path.toLowerCase().endsWith(
                                            '.age',
                                          )) {
                                            if (!ctx.mounted) return;
                                            final opts =
                                                await _showBackupImportDecryptDialog(
                                                  ctx,
                                                  s,
                                                );
                                            if (opts == null) return;
                                            passphrase = opts.passphrase;
                                            identity = opts.identity;
                                          }
                                          await app.backupImport(
                                            path,
                                            passphrase: passphrase,
                                            identity: identity,
                                          );
                                          app.notify(
                                            s.t('Backup restored', '备份已恢复'),
                                          );
                                        } catch (e) {
                                          app.notify(e.toString());
                                        }
                                      }()),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }

  Future<({String? passphrase, String? recipient})?> _showBackupExportDialog(
    BuildContext context,
    S s,
  ) async {
    final passCtl = TextEditingController();
    final confirmCtl = TextEditingController();
    final recipCtl = TextEditingController();
    var mode = 'plain';
    String? errorText;
    String? generatedSecret;
    try {
      return await showDialog<({String? passphrase, String? recipient})>(
        context: context,
        builder: (dialogCtx) => StatefulBuilder(
          builder: (dialogCtx, setDialogState) => AlertDialog(
            title: Text(s.t('Create Backup', '创建备份')),
            content: SizedBox(
              width: cmDialogContentWidth(dialogCtx, 380),
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    RadioGroup<String>(
                      groupValue: mode,
                      onChanged: (v) {
                        if (v == null) return;
                        setDialogState(() {
                          mode = v;
                          errorText = null;
                          generatedSecret = null;
                        });
                      },
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          RadioListTile<String>(
                            value: 'plain',
                            title: Text(
                              s.t('Plain .zip (default)', '明文 .zip（默认）'),
                            ),
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                          ),
                          RadioListTile<String>(
                            value: 'passphrase',
                            title: Text(
                              s.t(
                                'Passphrase (age scrypt)',
                                '口令加密（age scrypt）',
                              ),
                            ),
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                          ),
                          RadioListTile<String>(
                            value: 'recipient',
                            title: Text(
                              s.t(
                                'Post-Quantum Recipient (age1pq1... / age1...)',
                                '后量子公钥（age1pq1... / age1...）',
                              ),
                            ),
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                          ),
                        ],
                      ),
                    ),
                    if (mode == 'passphrase') ...[
                      const SizedBox(height: 8),
                      TextField(
                        controller: passCtl,
                        obscureText: true,
                        enableSuggestions: false,
                        autocorrect: false,
                        decoration: InputDecoration(
                          labelText: s.t('Passphrase', '口令'),
                          isDense: true,
                        ),
                      ),
                      const SizedBox(height: 8),
                      TextField(
                        controller: confirmCtl,
                        obscureText: true,
                        enableSuggestions: false,
                        autocorrect: false,
                        decoration: InputDecoration(
                          labelText: s.t('Confirm passphrase', '确认口令'),
                          isDense: true,
                        ),
                      ),
                    ] else if (mode == 'recipient') ...[
                      const SizedBox(height: 8),
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.center,
                        children: [
                          Expanded(
                            child: TextField(
                              key: const ValueKey('backup-recipient-field'),
                              controller: recipCtl,
                              enableSuggestions: false,
                              autocorrect: false,
                              decoration: InputDecoration(
                                labelText: s.t('Recipient public key', '接收方公钥'),
                                hintText: 'age1pq1... / age1...',
                                isDense: true,
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Flexible(
                            child: CmActionButton(
                              key: const ValueKey('backup-generate-keypair'),
                              label: s.t('Generate key pair', '生成新密钥对'),
                              compact: true,
                              onPressed: app.busy
                                  ? null
                                  : () => unawaited(() async {
                                      final keys = await app
                                          .generateAgeKeypair();
                                      if (!dialogCtx.mounted) return;
                                      if (mode != 'recipient') return;
                                      if (keys == null) {
                                        setDialogState(() {
                                          errorText = s.t(
                                            'Failed to generate key pair',
                                            '生成密钥对失败',
                                          );
                                        });
                                        return;
                                      }
                                      recipCtl.text = keys.publicKey;
                                      setDialogState(() {
                                        generatedSecret = keys.secretKey;
                                        errorText = null;
                                      });
                                    }()),
                            ),
                          ),
                        ],
                      ),
                      if (generatedSecret != null) ...[
                        const SizedBox(height: 10),
                        Container(
                          key: const ValueKey('backup-private-key-panel'),
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(
                            color: CmTokens.of(dialogCtx).error
                                .withValues(alpha: 0.06),
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(
                              color: CmTokens.of(dialogCtx).error
                                  .withValues(alpha: 0.4),
                            ),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Text(
                                s.t(
                                  'The app does not save this private key. Back it up now: if you lose it, the backup cannot be decrypted.',
                                  '应用不会保存私钥。请在导出前自行备份；丢失私钥将无法解密备份文件。',
                                ),
                                style: TextStyle(
                                  fontSize: 12,
                                  color: CmTokens.of(dialogCtx).error,
                                ),
                              ),
                              const SizedBox(height: 8),
                              SelectableText(
                                generatedSecret!,
                                key: const ValueKey('backup-private-key-text'),
                                style: const TextStyle(
                                  fontFamily: 'monospace',
                                  fontSize: 12,
                                ),
                              ),
                              const SizedBox(height: 8),
                              Wrap(
                                spacing: 8,
                                runSpacing: 8,
                                children: [
                                  CmActionButton(
                                    key: const ValueKey(
                                      'backup-copy-private-key',
                                    ),
                                    label: s.t('Copy private key', '复制私钥'),
                                    compact: true,
                                    onPressed: () => unawaited(() async {
                                      final secret = generatedSecret;
                                      if (secret == null) return;
                                      await Clipboard.setData(
                                        ClipboardData(text: secret),
                                      );
                                      app.notify(
                                        s.t('Private key copied', '私钥已复制'),
                                      );
                                    }()),
                                  ),
                                  CmActionButton(
                                    key: const ValueKey(
                                      'backup-save-private-key',
                                    ),
                                    label: s.t('Save as .txt', '保存为 .txt 文件'),
                                    compact: true,
                                    onPressed: () => unawaited(() async {
                                      final secret = generatedSecret;
                                      if (secret == null) return;
                                      final path = await app.savePrivateKeyFile(
                                        secret,
                                      );
                                      if (path != null && dialogCtx.mounted) {
                                        app.notify(path);
                                      }
                                    }()),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      ],
                    ],
                    if (errorText != null) ...[
                      const SizedBox(height: 8),
                      Text(
                        errorText!,
                        style: TextStyle(
                          fontSize: 12,
                          color: CmTokens.of(dialogCtx).error,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(dialogCtx).pop(),
                child: Text(s.t('Cancel', '取消')),
              ),
              CmActionButton(
                label: s.t('Create', '创建'),
                primary: true,
                onPressed: () {
                  if (mode == 'plain') {
                    Navigator.of(dialogCtx)
                        .pop((passphrase: null, recipient: null));
                    return;
                  }
                  if (mode == 'passphrase') {
                    final pass = passCtl.text;
                    if (pass.isEmpty) {
                      setDialogState(() {
                        errorText = s.t('Passphrase is required', '请输入口令');
                      });
                      return;
                    }
                    if (pass != confirmCtl.text) {
                      setDialogState(() {
                        errorText = s.t(
                          'Passphrases do not match',
                          '两次输入的口令不一致',
                        );
                      });
                      return;
                    }
                    Navigator.of(dialogCtx)
                        .pop((passphrase: pass, recipient: null));
                    return;
                  }
                  final recip = recipCtl.text.trim();
                  if (recip.isEmpty || !recip.startsWith('age1')) {
                    setDialogState(() {
                      errorText = s.t(
                        'Enter a valid age1pq1... or age1... recipient',
                        '请输入有效的 age1pq1... 或 age1... 公钥',
                      );
                    });
                    return;
                  }
                  Navigator.of(dialogCtx)
                      .pop((passphrase: null, recipient: recip));
                },
              ),
            ],
          ),
        ),
      );
    } finally {
      generatedSecret = null;
      passCtl.clear();
      confirmCtl.clear();
      recipCtl.clear();
      passCtl.dispose();
      confirmCtl.dispose();
      recipCtl.dispose();
    }
  }

  Future<({String? passphrase, String? identity})?>
  _showBackupImportDecryptDialog(BuildContext context, S s) async {
    final passCtl = TextEditingController();
    final idCtl = TextEditingController();
    var mode = 'passphrase';
    String? errorText;
    try {
      return await showDialog<({String? passphrase, String? identity})>(
        context: context,
        builder: (dialogCtx) => StatefulBuilder(
          builder: (dialogCtx, setDialogState) => AlertDialog(
            title: Text(s.t('Decrypt Backup', '解密备份')),
            content: SizedBox(
              width: cmDialogContentWidth(dialogCtx, 380),
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    RadioGroup<String>(
                      groupValue: mode,
                      onChanged: (v) {
                        if (v == null) return;
                        setDialogState(() {
                          mode = v;
                          errorText = null;
                        });
                      },
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          RadioListTile<String>(
                            value: 'passphrase',
                            title: Text(
                              s.t(
                                'Passphrase (age scrypt)',
                                '口令解密（age scrypt）',
                              ),
                            ),
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                          ),
                          RadioListTile<String>(
                            value: 'identity',
                            title: Text(
                              s.t(
                                'Private Identity (AGE-SECRET-KEY-PQ-1... / AGE-SECRET-KEY-1...)',
                                '私钥（AGE-SECRET-KEY-PQ-1... / AGE-SECRET-KEY-1...）',
                              ),
                            ),
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 8),
                    if (mode == 'passphrase')
                      TextField(
                        controller: passCtl,
                        obscureText: true,
                        enableSuggestions: false,
                        autocorrect: false,
                        decoration: InputDecoration(
                          labelText: s.t('Passphrase', '口令'),
                          isDense: true,
                        ),
                      )
                    else
                      TextField(
                        controller: idCtl,
                        obscureText: true,
                        enableSuggestions: false,
                        autocorrect: false,
                        decoration: InputDecoration(
                          labelText: s.t('Private identity', '私钥'),
                          hintText:
                              'AGE-SECRET-KEY-PQ-1... / AGE-SECRET-KEY-1...',
                          isDense: true,
                        ),
                      ),
                    if (errorText != null) ...[
                      const SizedBox(height: 8),
                      Text(
                        errorText!,
                        style: TextStyle(
                          fontSize: 12,
                          color: CmTokens.of(dialogCtx).error,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(dialogCtx).pop(),
                child: Text(s.t('Cancel', '取消')),
              ),
              CmActionButton(
                label: s.t('Decrypt', '解密'),
                primary: true,
                onPressed: () {
                  if (mode == 'passphrase') {
                    final pass = passCtl.text;
                    if (pass.isEmpty) {
                      setDialogState(() {
                        errorText = s.t('Passphrase is required', '请输入口令');
                      });
                      return;
                    }
                    Navigator.of(dialogCtx)
                        .pop((passphrase: pass, identity: null));
                    return;
                  }
                  final identity = idCtl.text.trim();
                  if (identity.isEmpty) {
                    setDialogState(() {
                      errorText = s.t('Private identity is required', '请输入私钥');
                    });
                    return;
                  }
                  Navigator.of(dialogCtx)
                      .pop((passphrase: null, identity: identity));
                },
              ),
            ],
          ),
        ),
      );
    } finally {
      passCtl.clear();
      idCtl.clear();
      passCtl.dispose();
      idCtl.dispose();
    }
  }

  Future<void> _editPort(BuildContext context, S s) async {
    final key = s.t('New Port', '新端口');
    final res = await showGeneralFieldsDialog(
      context,
      title: s.t('Change Mixed Port', '更改混合端口'),
      initial: {key: app.settings['mixed-port'] ?? 7890},
      s: s,
      hint: s.t('mixed = http + socks', '混合端口同时支持 HTTP 与 SOCKS'),
      validate: (m) {
        final p = int.tryParse(m[key].toString());
        if (p == null || p < 0 || p > 65535) {
          return s.t(
            'Port must be an integer between 0 to 65535',
            '端口必须为 0 至 65535 之间的整数',
          );
        }
        return null;
      },
    );
    if (res != null) {
      await app.setSetting('mixed-port', int.parse(res[key].toString()));
    }
  }

  Future<void> _chooseLogLevel(BuildContext context, S s) async {
    const values = ['silent', 'error', 'warning', 'info', 'debug'];
    final idx = await showCmChoiceDialog(
      context,
      title: s.t('Change Log Level', '更改日志级别'),
      items: values.map(s.optionLabel).toList(),
      detail: s.t(
        'silent will prevent .log file to generate on next startup',
        '设为静默后，下次启动将不再生成日志文件。',
      ),
    );
    if (idx != null) {
      await app.setSetting('log-level', values[idx]);
    }
  }

  String _accessLabel(S s) {
    switch ((app.settings['androidAccessMode'] ?? '').toString()) {
      case 'allow':
        return s.t('Allowlist', '仅允许选中应用');
      case 'block':
        return s.t('Blocklist', '选中应用直连');
      default:
        return s.t('Off', '关闭');
    }
  }

  String _tunStackLabel(S s) {
    final stack = ((app.settings['tun'] as Json?)?['stack'] ?? 'gvisor')
        .toString();
    return s.t('TUN Stack', 'TUN 协议栈') == 'TUN Stack'
        ? stack
        : switch (stack) {
            'system' => '系统',
            'mixed' => '混合',
            _ => 'gVisor',
          };
  }

  Future<void> _chooseTunStack(BuildContext ctx, S s) {
    final tun = (app.settings['tun'] as Json?) ?? <String, dynamic>{};
    final current = (tun['stack'] ?? 'gvisor').toString();
    return showDialog(
      context: ctx,
      builder: (dialogCtx) => AlertDialog(
        title: Text(s.t('TUN Stack', 'TUN 协议栈')),
        content: SizedBox(
          width: 320,
          child: RadioGroup<String>(
            groupValue: current,
            onChanged: (v) {
              Navigator.of(dialogCtx).pop();
              final next = <String, dynamic>{
                ...tun,
                'enable': tun['enable'] ?? false,
              };
              if (v == null || v == 'gvisor') {
                next.remove('stack');
              } else {
                next['stack'] = v;
              }
              unawaited(app.setSetting('tun', next));
            },
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final value in ['gvisor', 'system', 'mixed'])
                  RadioListTile<String>(
                    value: value,
                    title: Text(switch (value) {
                      'system' => s.t('System', '系统'),
                      'mixed' => s.t('Mixed', '混合'),
                      _ => 'gVisor',
                    }),
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                  ),
                const SizedBox(height: 4),
                Text(
                  s.t('Applied the next time the tunnel starts.', '下次隧道启动时生效。'),
                  style: const TextStyle(fontSize: 12),
                ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogCtx).pop(),
            child: Text(s.t('Cancel', '取消')),
          ),
        ],
      ),
    );
  }

  String _findProcessLabel(S s) {
    final mode = (app.settings['find-process-mode'] ?? 'off').toString();
    return switch (mode) {
      'strict' => s.t('Strict', '严格'),
      'always' => s.t('Always', '始终'),
      _ => s.t('Off', '关闭'),
    };
  }

  Future<void> _chooseFindProcessMode(BuildContext ctx, S s) {
    final current = (app.settings['find-process-mode'] ?? 'off').toString();
    return showDialog(
      context: ctx,
      builder: (dialogCtx) => AlertDialog(
        title: Text(s.t('Find Process Mode', '进程查找模式')),
        content: SizedBox(
          width: 320,
          child: RadioGroup<String>(
            groupValue: current,
            onChanged: (v) {
              Navigator.of(dialogCtx).pop();
              if (v != null) {
                unawaited(app.setSetting('find-process-mode', v));
              }
            },
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final value in ['off', 'strict', 'always'])
                  RadioListTile<String>(
                    value: value,
                    title: Text(switch (value) {
                      'strict' => s.t('Strict', '严格（仅代理连接查找）'),
                      'always' => s.t('Always', '始终查找'),
                      _ => s.t('Off', '关闭'),
                    }),
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                  ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogCtx).pop(),
            child: Text(s.t('Cancel', '取消')),
          ),
        ],
      ),
    );
  }

  Future<void> _editYamlDocument(
    BuildContext ctx,
    S s,
    String title,
    String settingsKey, {
    String? hint,
  }) async {
    final controller = TextEditingController(
      text: (app.settings[settingsKey] ?? '').toString(),
    );
    try {
      await showDialog<void>(
        context: ctx,
        builder: (dialogCtx) => AlertDialog(
          title: Text(title),
          content: SizedBox(
            width: cmDialogContentWidth(dialogCtx, 420),
            height: 320,
            child: TextField(
              controller: controller,
              maxLines: null,
              expands: true,
              style: CmTheme.tabular(const TextStyle(fontSize: 12.5)),
              decoration: InputDecoration(
                border: const OutlineInputBorder(),
                hintText: hint,
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogCtx).pop(),
              child: Text(s.t('Cancel', '取消')),
            ),
            CmActionButton(
              label: s.t('Save', '保存'),
              primary: true,
              onPressed: () {
                final text = controller.text;
                Navigator.of(dialogCtx).pop();
                unawaited(app.setSetting(settingsKey, text));
              },
            ),
          ],
        ),
      );
    } finally {
      controller.dispose();
    }
  }

  Future<void> _editAccessControl(BuildContext ctx, S s) {
    final mode = (app.settings['androidAccessMode'] ?? '').toString();
    final packages =
        (app.settings['androidAccessPackages'] as List?)
            ?.map((e) => e.toString())
            .toList() ??
        <String>[];
    var picked = mode;
    var pickedPackages = List<String>.from(packages);
    return showDialog(
      context: ctx,
      builder: (dialogCtx) => StatefulBuilder(
        builder: (dialogCtx, setDialogState) => AlertDialog(
          title: Text(s.t('Per-App Proxy', '分应用代理')),
          content: SizedBox(
            width: cmDialogContentWidth(dialogCtx, 360),
            child: RadioGroup<String>(
              groupValue: picked,
              onChanged: (v) => setDialogState(() {
                if (v != null) picked = v;
              }),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  RadioListTile<String>(
                    value: '',
                    title: Text(s.t('Off', '关闭')),
                    subtitle: Text(
                      s.t('All apps go through the tunnel', '全部应用都经过 VPN 隧道'),
                    ),
                    contentPadding: EdgeInsets.zero,
                    dense: true,
                  ),
                  RadioListTile<String>(
                    value: 'allow',
                    title: Text(s.t('Allowlist', '仅允许选中应用')),
                    subtitle: Text(
                      s.t(
                        'Only the selected apps use the tunnel',
                        '只有选中的应用走 VPN，其余直连',
                      ),
                    ),
                    contentPadding: EdgeInsets.zero,
                    dense: true,
                  ),
                  RadioListTile<String>(
                    value: 'block',
                    title: Text(s.t('Blocklist', '选中应用直连')),
                    subtitle: Text(
                      s.t(
                        'Selected apps bypass the tunnel',
                        '选中的应用不走 VPN，直接连接',
                      ),
                    ),
                    contentPadding: EdgeInsets.zero,
                    dense: true,
                  ),
                  if (picked.isNotEmpty)
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      dense: true,
                      title: Text(s.t('Choose apps', '选择应用')),
                      subtitle: Text(
                        '${pickedPackages.length} ${s.t('selected', '已选')}',
                      ),
                      trailing: const Icon(Icons.chevron_right),
                      onTap: () async {
                        final selected = await _pickApps(
                          dialogCtx,
                          s,
                          pickedPackages,
                        );
                        if (selected != null && dialogCtx.mounted) {
                          setDialogState(() => pickedPackages = selected);
                        }
                      },
                    ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogCtx).pop(),
              child: Text(s.t('Cancel', '取消')),
            ),
            CmActionButton(
              label: s.t('Save', '保存'),
              primary: true,
              onPressed: () {
                Navigator.of(dialogCtx).pop();
                unawaited(app.setAndroidAccessControl(picked, pickedPackages));
              },
            ),
          ],
        ),
      ),
    );
  }

  Future<List<String>?> _pickApps(
    BuildContext ctx,
    S s,
    List<String> selected,
  ) async {
    final picked = Set<String>.from(selected);
    final appsFuture = app.listInstalledApps();
    var needle = '';
    return showDialog<List<String>>(
      context: ctx,
      builder: (dialogCtx) => AlertDialog(
        title: Text(s.t('Choose apps', '选择应用')),
        content: SizedBox(
          width: 360,
          height: 420,
          child: FutureBuilder<List<Map<String, String>>>(
            future: appsFuture,
            builder: (ctx, snap) {
              if (snap.hasError) {
                return Center(
                  child: Text(
                    snap.error.toString(),
                    textAlign: TextAlign.center,
                  ),
                );
              }
              if (!snap.hasData) {
                return const Center(child: CircularProgressIndicator());
              }
              final apps = snap.data!;
              return StatefulBuilder(
                builder: (listCtx, setListState) {
                  final lowerNeedle = needle.toLowerCase();
                  final filtered = apps
                      .where(
                        (a) =>
                            lowerNeedle.isEmpty ||
                            a['label']!.toLowerCase().contains(lowerNeedle) ||
                            a['package']!.toLowerCase().contains(lowerNeedle),
                      )
                      .toList();
                  return Column(
                    children: [
                      TextField(
                        decoration: InputDecoration(
                          prefixIcon: const Icon(Icons.search),
                          hintText: s.t('Search', '搜索'),
                          isDense: true,
                        ),
                        onChanged: (v) => setListState(() => needle = v.trim()),
                      ),
                      Expanded(
                        child: ListView.builder(
                          itemCount: filtered.length,
                          itemBuilder: (_, i) {
                            final a = filtered[i];
                            final pkg = a['package']!;
                            return CheckboxListTile(
                              value: picked.contains(pkg),
                              onChanged: (on) => setListState(() {
                                if (on ?? false) {
                                  picked.add(pkg);
                                } else {
                                  picked.remove(pkg);
                                }
                              }),
                              title: Text(
                                a['label']!,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              subtitle: Text(
                                pkg,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(fontSize: 11.5),
                              ),
                              dense: true,
                              contentPadding: EdgeInsets.zero,
                            );
                          },
                        ),
                      ),
                    ],
                  );
                },
              );
            },
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogCtx).pop(),
            child: Text(s.t('Cancel', '取消')),
          ),
          CmActionButton(
            label: s.t('Save', '保存'),
            primary: true,
            onPressed: () => Navigator.of(dialogCtx).pop(picked.toList()),
          ),
        ],
      ),
    );
  }

  Future<void> _manageService(
    BuildContext context,
    S s,
    bool active,
    bool needUpdate,
  ) async {
    final idx = await showCmChoiceDialog(
      context,
      title: s.t('Service management', '服务管理'),
      items: [
        s.t('Install', '安装'),
        s.t('Uninstall', '卸载'),
        if (needUpdate) s.t('Update', '更新'),
      ],
      detail:
          s.t('Current status: ', '当前状态：') +
          (active ? s.t('Active', '运行中') : s.t('Inactive', '未运行')),
    );
    if (idx == 0 || idx == 1) {
      await app.operate(() => app.core.serviceMode(value: idx == 0));
    } else if (idx == 2) {
      await app.operate(() => app.core.serviceMode(value: true, key: 'update'));
    }
  }

  Future<void> _editMixin(BuildContext context, S s) async {
    final isJs = app.settings['mixinType'] == 'JavaScript';
    final key = isJs ? 'mixinJsText' : 'mixin';
    final text = await editDocumentContent(
      context,
      app,
      title: isJs ? 'Mixin JavaScript' : s.t('Mixin YAML', '混合配置 YAML'),
      content: (app.settings[key] ?? '').toString(),
      ext: isJs ? 'js' : 'yaml',
      internalOnly: true,
    );
    if (text != null) {
      await app.setSetting(key, text);
    }
  }

  Future<void> _editGeo(BuildContext context, S s) async {
    final options = await app.core.geoOptions();
    if (!context.mounted) return;
    final keyLabel = s.t('MaxMind User License Key', 'MaxMind 授权密钥');
    final data = await showGeneralFieldsDialog(
      context,
      title: s.t('Update GeoIP database', '更新 GeoIP 数据库'),
      initial: {
        keyLabel: options['license'] ?? '',
        'URL': options['url'] ?? 'https://github.com/MetaCubeX/meta-rules-dat/releases/download/latest/country.mmdb',
      },
      s: s,
      hint: s.t('Input fields are alternative', '填写任意一项即可'),
      hidden: {keyLabel},
    );
    if (data == null) return;
    await app.operate(
      () => app.core.updateMmdb(
        url: data['URL']?.toString(),
        text: data[keyLabel]?.toString(),
        choice: 'progress',
      ),
    );
  }

  Future<void> _terminalMenu(BuildContext context, S s) async {
    final port = (app.settings['mixed-port'] as num?)?.toInt() ?? 7890;
    var admin = false;
    if (app.isWindows) {
      final options = [
        'CMD',
        'PowerShell',
        'Windows Terminal',
        s.t('Copy Commands Only', '仅复制命令'),
      ];
      final selected = await showCmChoiceDialog(
        context,
        title: s.t('Open terminal with proxy set up', '打开已配置代理的终端'),
        detail: s.t('Select a terminal', '选择终端'),
        items: options,
        extra: StatefulBuilder(
          builder: (ctx, upd) => CheckboxListTile(
            value: admin,
            title: Text(s.t('run as admin', '以管理员身份运行')),
            controlAffinity: ListTileControlAffinity.leading,
            contentPadding: EdgeInsets.zero,
            dense: true,
            onChanged: (v) => upd(() => admin = v == true),
          ),
        ),
      );
      if (selected == null) return;
      if (selected != 3) {
        await app.operate(
          () => _openWindowsTerminal(
            port: port,
            terminal: options[selected],
            admin: admin,
          ),
        );
        return;
      }
      if (!context.mounted) return;
    }
    await _copyProxyCommands(context, s);
  }

  Future<void> _copyProxyCommands(BuildContext context, S s) async {
    final port = (app.settings['mixed-port'] as num?)?.toInt() ?? 7890;
    var choice = 2;
    if (app.isWindows) {
      final selected = await showCmChoiceDialog(
        context,
        title: s.t('Copy proxy setting commands', '复制代理配置命令'),
        detail: s.t('Select a terminal', '选择终端'),
        items: ['CMD', 'PowerShell', s.t('Custom', '自定义')],
      );
      if (selected == null) return;
      choice = selected;
      if (!context.mounted) return;
    }
    final address = 'http://127.0.0.1:$port';
    String cmd;
    if (choice == 0) {
      cmd = 'set "http_proxy=$address" & set "https_proxy=$address"';
    } else if (choice == 1) {
      cmd = '\$Env:http_proxy="$address";\$Env:https_proxy="$address"';
    } else {
      const standard =
          'export https_proxy=http://127.0.0.1:%mixedPort%;export http_proxy=http://127.0.0.1:%mixedPort%;export all_proxy=socks5://127.0.0.1:%mixedPort%';
      final saved = await showCmPrompt(
        context,
        title: s.t('Copy Command', '复制命令'),
        initial: (app.settings['proxyCommand'] ?? standard).toString(),
        saveLabel: s.t('Copy', '复制'),
        cancelLabel: s.t('Cancel', '取消'),
      );
      if (saved == null || saved.trim().isEmpty) return;
      await app.setSetting('proxyCommand', saved);
      final addresses = await app.core.networkInterfaces();
      cmd = saved.replaceAll('%mixedPort%', '$port').replaceAllMapped(
        RegExp(r'%([^%]+)%'),
        (m) {
          final name = m.group(1) ?? '';
          final match = addresses.cast<Json?>().firstWhere(
            (e) => e?['name'] == name,
            orElse: () => null,
          );
          return (match?['address'] ?? '').toString();
        },
      );
    }
    await Clipboard.setData(ClipboardData(text: cmd));
    app.notify(s.t('Copied to clipboard', '已复制到剪贴板'));
  }

  Future<void> _tapDialog(BuildContext context, S s) async {
    final opts = <String, dynamic>{
      'ip': '10.0.0.1',
      'subnet': '255.255.255.0',
      'gateway': '10.0.0.0',
      ...?app.settings['tapOptions'] as Json?,
    };
    final action = await showCmChoiceDialog(
      context,
      title: s.t('TAP device management', 'TAP 设备管理'),
      detail: s.t(
        'An adapter named "cfw-tap" routes traffic into core.',
        '名为 cfw-tap 的虚拟网卡会将流量路由至内核。',
      ),
      items: [
        s.t('Install', '安装'),
        s.t('Remove', '卸载'),
        s.t('Customize', '自定义'),
      ],
    );
    if (action == null) return;
    if (action == 0 || action == 1) {
      await app.operate(() async {
        await _windowsAction(action == 0 ? 'TapInstall' : 'TapRemove', opts);
        await app.core.reconcileTap();
        app.notify(
          action == 0
              ? s.t('cfw-tap device has been installed', 'cfw-tap 设备已安装')
              : s.t('cfw-tap device has been removed', 'cfw-tap 设备已卸载'),
        );
      });
      return;
    }
    if (!context.mounted) return;
    final labels = [
      s.t('IP Address', 'IP 地址'),
      s.t('Subnet Mask', '子网掩码'),
      s.t('Default Gateway', '默认网关'),
    ];
    final keys = ['ip', 'subnet', 'gateway'];
    final res = await showGeneralFieldsDialog(
      context,
      title: s.t('TAP device', 'TAP 设备'),
      initial: {for (var n = 0; n < 3; n++) labels[n]: opts[keys[n]]},
      s: s,
      hint: s.t(
        'An adapter named "cfw-tap" routes traffic into core.',
        '名为 cfw-tap 的虚拟网卡会将流量路由至内核。',
      ),
      validate: (v) =>
          v.values.any(
            (a) =>
                InternetAddress.tryParse(a.toString())?.type !=
                InternetAddressType.IPv4,
          )
          ? s.t('Enter valid IPv4 addresses.', '请输入有效的 IPv4 地址。')
          : null,
    );
    if (res != null) {
      await app.setSetting('tapOptions', {
        for (var n = 0; n < 3; n++) keys[n]: res[labels[n]],
      });
    }
  }
}

String? _windowsShell() {
  final pf =
      Platform.environment['ProgramW6432'] ??
      Platform.environment['ProgramFiles'];
  if (pf != null && pf.isNotEmpty) {
    final modern = File('$pf\\PowerShell\\7\\pwsh.exe');
    if (modern.existsSync()) return modern.path;
  }
  final root = Platform.environment['SystemRoot'];
  if (root != null && root.isNotEmpty) {
    final legacy = File(
      '$root\\System32\\WindowsPowerShell\\v1.0\\powershell.exe',
    );
    if (legacy.existsSync()) return legacy.path;
  }
  return null;
}

String? _windowsCmd() {
  final root = Platform.environment['SystemRoot'] ?? r'C:\Windows';
  final cmd = File('$root\\System32\\cmd.exe');
  return cmd.existsSync() ? cmd.path : null;
}

String? _windowsTerminal() {
  final local = Platform.environment['LOCALAPPDATA'];
  if (local != null && local.isNotEmpty) {
    final wt = File('$local\\Microsoft\\WindowsApps\\wt.exe');
    if (wt.existsSync()) return wt.path;
  }
  return null;
}

Future<void> _openWindowsTerminal({
  required int port,
  required String terminal,
  required bool admin,
}) async {
  if (admin) {
    await _windowsAction('Terminal', {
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
  final cmd = _windowsCmd();
  final ps = _windowsShell();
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
      final wt = _windowsTerminal();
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

String _generalWindowsScript() =>
    File(Platform.resolvedExecutable).parent.uri
        .resolve('native/general-windows.ps1')
        .toFilePath();

Future<String> _windowsAction(String action, [Json args = const {}]) async {
  final script = _generalWindowsScript();
  if (!File(script).existsSync()) {
    throw StateError('general-windows.ps1 is not available.');
  }
  final shell = _windowsShell();
  if (shell == null) {
    throw StateError('Windows PowerShell is not available.');
  }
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
    'Modern',
    '-Request',
    base64Encode(utf8.encode(jsonEncode(args))),
  ]);
  if (result.exitCode != 0) {
    throw StateError(result.stderr.toString().trim());
  }
  return result.stdout.toString().trim();
}

Json _firewallRequest(AppState app) {
  final core = (app.state['corePath'] ?? '').toString();
  final home = (app.state['home'] ?? '').toString();
  return {
    if (core.isNotEmpty) 'core': core,
    if (home.isNotEmpty) 'cores': '$home\\cores',
  };
}

class _FirewallToolIcon extends StatefulWidget {
  const _FirewallToolIcon({required this.app, required this.s});

  final AppState app;
  final S s;

  @override
  State<_FirewallToolIcon> createState() => _FirewallToolIconState();
}

class _FirewallToolIconState extends State<_FirewallToolIcon> {
  bool _enabled = false;
  bool _checking = false;
  String _lastCore = '';

  @override
  void initState() {
    super.initState();
    _syncStatus();
  }

  @override
  void didUpdateWidget(covariant _FirewallToolIcon oldWidget) {
    super.didUpdateWidget(oldWidget);
    final core = (widget.app.state['corePath'] ?? '').toString();
    if (core != _lastCore) {
      _syncStatus();
    }
  }

  Future<void> _syncStatus() async {
    final core = (widget.app.state['corePath'] ?? '').toString();
    _lastCore = core;
    if (core.isEmpty || !File(_generalWindowsScript()).existsSync()) return;
    try {
      final value = await _windowsAction(
        'FirewallStatus',
        _firewallRequest(widget.app),
      );
      if (mounted && _lastCore == core) {
        setState(() => _enabled = value == 'true');
      }
    } catch (_) {
      if (mounted && _lastCore == core) {
        setState(() => _enabled = false);
      }
    }
  }

  Future<void> _toggle() async {
    if (_checking) return;
    setState(() => _checking = true);
    try {
      await widget.app.operate(() async {
        final req = _firewallRequest(widget.app);
        final exists = await _windowsAction('FirewallStatus', req) == 'true';
        await _windowsAction(exists ? 'FirewallRemove' : 'FirewallAdd', req);
        await _syncStatus();
      });
    } finally {
      if (mounted) setState(() => _checking = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = CmTokens.of(context);
    return _ToolIcon(
      icon: _enabled ? Icons.verified_user : Icons.shield_outlined,
      color: _enabled ? tokens.accentSignal : tokens.inkMuted,
      tooltip: _enabled
          ? widget.s.t('Remove firewall rule', '移除防火墙放行规则')
          : widget.s.t('Add firewall rule', '添加防火墙放行规则'),
      onPressed: _toggle,
    );
  }
}

class _AndroidTunnelCard extends StatelessWidget {
  const _AndroidTunnelCard({required this.app, required this.s});

  final AppState app;
  final S s;

  @override
  Widget build(BuildContext context) {
    final tokens = CmTokens.of(context);
    final active = app.vpnActive;
    return CmSurface(
      padding: const EdgeInsets.all(14),
      borderColor: active ? tokens.accentSignal : tokens.border,
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  s.t('VPN Tunnel', 'VPN 隧道'),
                  style: const TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  active
                      ? s.t(
                          'Active · ${app.activeProfileName}',
                          '运行中 · ${app.activeProfileName}',
                        )
                      : s.t(
                          'Tap Connect to route device traffic',
                          '点击开启即可接管设备流量',
                        ),
                  style: TextStyle(fontSize: 12.5, color: tokens.inkMuted),
                ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          SizedBox(
            height: 48,
            child: CmActionButton(
              label: active ? s.t('Disconnect', '断开') : s.t('Connect', '连接'),
              primary: !active,
              danger: active,
              onPressed: app.busy ? null : app.toggleAndroidVpn,
            ),
          ),
        ],
      ),
    );
  }
}

class _GeneralRow extends StatelessWidget {
  const _GeneralRow({
    required this.label,
    required this.trailing,
    this.tools = const [],
    this.compact = false,
  });

  final String label;
  final Widget trailing;
  final List<Widget> tools;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    return ConstrainedBox(
      constraints: BoxConstraints(minHeight: compact ? 52 : 40),
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: compact ? 14 : 18,
          vertical: compact ? 6 : 4,
        ),
        child: Row(
          children: [
            Expanded(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
            if (tools.isNotEmpty) ...[const SizedBox(width: 6), ...tools],
            const SizedBox(width: 8),
            // Flexible: a trailing wider than the remaining space shrinks
            // (and clips) instead of throwing RenderFlex overflow at
            // narrow widths.
            Flexible(
              child: Align(alignment: Alignment.centerRight, child: trailing),
            ),
          ],
        ),
      ),
    );
  }
}

class _ToolIcon extends StatelessWidget {
  const _ToolIcon({
    required this.icon,
    required this.tooltip,
    required this.onPressed,
    this.color,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onPressed;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final tokens = CmTokens.of(context);
    final touch = Platform.isAndroid ? 48.0 : 32.0;
    return IconButton(
      tooltip: tooltip,
      onPressed: onPressed,
      padding: EdgeInsets.zero,
      constraints: BoxConstraints.tightFor(width: touch, height: touch),
      icon: Icon(icon, size: 17, color: color ?? tokens.inkMuted),
    );
  }
}

class _LinkValue extends StatelessWidget {
  const _LinkValue({
    required this.text,
    required this.onTap,
    this.tabular = false,
  });

  final String text;
  final VoidCallback onTap;
  final bool tabular;

  @override
  Widget build(BuildContext context) {
    final tokens = CmTokens.of(context);
    final style = TextStyle(
      fontSize: 13.5,
      fontWeight: FontWeight.w500,
      color: tokens.inkPrimary,
      decoration: TextDecoration.underline,
      decorationStyle: TextDecorationStyle.dotted,
      decorationColor: tokens.inkMuted,
    );
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(CmTheme.controlRadius),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
        child: ConstrainedBox(
          // Long values must never push their row past the viewport; the
          // full value stays available in the Core page header pill.
          constraints: const BoxConstraints(maxWidth: 160),
          child: Text(
            text,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: tabular ? CmTheme.tabular(style) : style,
          ),
        ),
      ),
    );
  }
}
