part of 'main.dart';

class CfwCoreMaintenanceBody extends StatelessWidget {
  const CfwCoreMaintenanceBody({
    super.key,
    required this.chinese,
    required this.busy,
    required this.runningVersion,
    required this.availableTag,
    required this.canRestore,
    required this.language,
    required this.statusMessage,
    required this.statusError,
    required this.onCheckUpdates,
    required this.onInstallUpdate,
    required this.onRestoreCore,
    required this.onValidateConfig,
    required this.onRestartCore,
    required this.onOpenLogs,
    required this.onOpenFolder,
    required this.onLinkProfiles,
    required this.onImportProfiles,
    required this.onLanguageChanged,
    this.onFlushFakeIp,
    this.onFlushDns,
    this.subconverterAvailable = false,
    this.subconverterRunning = false,
    this.onOpenSubconverter,
    this.onStopSubconverter,
  });

  final bool chinese,
      busy,
      canRestore,
      statusError,
      subconverterAvailable,
      subconverterRunning;
  final String runningVersion, language, statusMessage;
  final String? availableTag;
  final VoidCallback onCheckUpdates,
      onInstallUpdate,
      onRestoreCore,
      onValidateConfig,
      onRestartCore,
      onOpenLogs,
      onOpenFolder,
      onLinkProfiles,
      onImportProfiles;
  final VoidCallback? onFlushFakeIp,
      onFlushDns,
      onOpenSubconverter,
      onStopSubconverter;
  final ValueChanged<String> onLanguageChanged;

  String tr(String en, String zh) => chinese ? zh : en;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final dark = theme.brightness == Brightness.dark;
    final hasUpdate =
        availableTag != null &&
        availableTag!.isNotEmpty &&
        availableTag != runningVersion;
    final cardColor = dark ? const Color(0xff383645) : const Color(0xfff7f7f9);
    Widget section(String title, List<Widget> children) => Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.fromLTRB(20, 14, 20, 18),
      decoration: BoxDecoration(
        color: cardColor,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: theme.dividerColor.withValues(alpha: .6)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: const TextStyle(fontSize: 16.5, fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 10),
          ...children,
        ],
      ),
    );
    Widget actionButton(
      String label,
      VoidCallback onTap, {
      bool primary = false,
    }) => OutlinedButton(
      style: OutlinedButton.styleFrom(
        backgroundColor: primary
            ? const Color(0xff41b883)
            : theme.scaffoldBackgroundColor,
        foregroundColor: primary ? Colors.white : theme.colorScheme.onSurface,
        side: BorderSide(
          color: primary ? const Color(0xff41b883) : theme.dividerColor,
        ),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(4)),
      ),
      onPressed: busy ? null : onTap,
      child: Text(label, style: const TextStyle(fontSize: 13.5)),
    );
    return ListView(
      padding: const EdgeInsets.fromLTRB(24, 18, 24, 24),
      children: [
        section(tr('Core updates', '内核更新'), [
          Wrap(
            spacing: 8,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                '${tr('Running core', '运行中的内核')} · ${runningVersion.isEmpty ? tr('Unknown', '未知') : 'Mihomo $runningVersion'}',
                style: const TextStyle(fontSize: 14),
              ),
              if (hasUpdate)
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: const Color(0xff41b883).withValues(alpha: .16),
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    '${tr('Available', '可用版本')} · $availableTag',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w500,
                      color: dark
                          ? const Color(0xff7fe3b4)
                          : const Color(0xff207e48),
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            tr('Processes and service', '进程与服务'),
            style: TextStyle(
              fontSize: 12,
              color: dark ? Colors.white70 : const Color(0xff5c6b77),
            ),
          ),
          const SizedBox(height: 2),
          const Text(
            'ModernSparkle-Native.exe, mihomo.exe, cfw-bridge.exe, cfw-system.exe, CFWNativeMihomo',
            style: TextStyle(fontSize: 12),
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              actionButton(
                tr('Check for updates', '检查更新'),
                onCheckUpdates,
                primary: !hasUpdate,
              ),
              if (hasUpdate)
                actionButton(
                  tr('Install update', '安装更新'),
                  onInstallUpdate,
                  primary: true,
                ),
              if (canRestore)
                actionButton(
                  tr('Restore previous core', '回滚上一版本'),
                  onRestoreCore,
                ),
            ],
          ),
        ]),
        section(tr('Core & Profiles', '内核与配置'), [
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              actionButton(
                tr('Validate configuration', '校验配置'),
                onValidateConfig,
              ),
              actionButton(tr('Restart core', '重启内核'), onRestartCore),
              actionButton(tr('Open core logs', '打开内核日志'), onOpenLogs),
              actionButton(
                tr('Open configuration folder', '打开配置目录'),
                onOpenFolder,
              ),
              actionButton(
                tr('Link subscription profiles', '关联订阅目录'),
                onLinkProfiles,
              ),
              actionButton(
                tr('Import subscription profiles', '导入订阅配置'),
                onImportProfiles,
              ),
              if (onFlushFakeIp != null)
                actionButton(tr('Flush FakeIP', '清空 FakeIP'), onFlushFakeIp!),
              if (onFlushDns != null)
                actionButton(tr('Flush DNS', '清空 DNS'), onFlushDns!),
              if (subconverterAvailable && onOpenSubconverter != null)
                actionButton(
                  subconverterRunning
                      ? tr('Open Subconverter', '打开本地订阅转换')
                      : tr('Local Subconverter', '本地订阅转换'),
                  onOpenSubconverter!,
                ),
              if (subconverterRunning && onStopSubconverter != null)
                actionButton(
                  tr('Stop Subconverter', '停止订阅转换'),
                  onStopSubconverter!,
                ),
            ],
          ),
        ]),
        section(tr('Language', '语言'), [
          CfwSelect<String>(
            value: language == 'zh-CN' ? 'zh-CN' : 'en',
            items: const ['en', 'zh-CN'],
            label: (v) => v == 'zh-CN' ? '简体中文' : 'English',
            onChanged: onLanguageChanged,
            dropdown: true,
          ),
        ]),
        Padding(
          padding: const EdgeInsets.only(top: 2, left: 2),
          child: Text(
            tr('MiSans typeface by Xiaomi.', '本软件使用小米 MiSans 字体。'),
            style: TextStyle(
              fontSize: 12.5,
              color: theme.colorScheme.onSurface.withValues(alpha: .65),
            ),
          ),
        ),
        if (busy || statusMessage.isNotEmpty)
          Container(
            margin: const EdgeInsets.only(top: 12),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(
              color: statusError && !busy
                  ? const Color(0xffe74949).withValues(alpha: .10)
                  : cardColor,
              borderRadius: BorderRadius.circular(6),
              border: Border.all(
                color: statusError && !busy
                    ? const Color(0xffe74949).withValues(alpha: .5)
                    : theme.dividerColor,
              ),
            ),
            child: Semantics(
              container: true,
              liveRegion: true,
              child: SelectableText(
                busy ? tr('Working…', '处理中…') : statusMessage,
                style: TextStyle(
                  fontSize: 13,
                  color: statusError && !busy ? const Color(0xffe74949) : null,
                ),
              ),
            ),
          ),
      ],
    );
  }
}

extension _CorePageView on _ClientState {
  Future<void> _runCoreAction(Future<String> Function() action) async {
    if (busy) return;
    repaint(() {
      busy = true;
      coreStatus = '';
      coreStatusError = false;
    });
    try {
      final msg = await action();
      await sync();
      if (mounted) {
        repaint(() {
          coreStatus = msg;
          coreStatusError = false;
        });
      }
    } catch (e) {
      if (mounted) {
        repaint(() {
          coreStatus = e.toString();
          coreStatusError = true;
        });
      }
    } finally {
      if (mounted) repaint(() => busy = false);
    }
    await poll();
  }

  Widget corePage() {
    final running = (state['version']?['version'] ?? '').toString().trim();
    return Column(
      children: [
        pageHeader(
          child: Align(
            alignment: Alignment.centerLeft,
            child: Text(tr('Core', '内核'), style: const TextStyle(fontSize: 20)),
          ),
        ),
        Expanded(
          child: CfwCoreMaintenanceBody(
            chinese: zh,
            busy: busy,
            runningVersion: running,
            availableTag: availableCoreTag,
            canRestore: settings['previousCore'] != null,
            language: (settings['language'] ?? 'en').toString(),
            statusMessage: coreStatus,
            statusError: coreStatusError,
            onCheckUpdates: () => _runCoreAction(() async {
              final tag = (await api.call('check-core') as String).trim();
              if (tag == running) {
                availableCoreTag = null;
                return tr('Up to date', '已是最新版本');
              }
              availableCoreTag = tag;
              return '${tr('Available', '可用版本')} · $tag';
            }),
            onInstallUpdate: () => _runCoreAction(() async {
              final tag = (await api.call('update-core') ?? '')
                  .toString()
                  .trim();
              availableCoreTag = null;
              return tag.isEmpty ? tr('Core updated', '内核已更新') : 'Mihomo $tag';
            }),
            onRestoreCore: () async {
              if (!await confirm(
                tr(
                  'Did you mean to restore the previous core?',
                  '确定恢复到上一个内核版本吗？',
                ),
              )) {
                return;
              }
              await _runCoreAction(() async {
                final tag = (await api.call('rollback-core') ?? '').toString();
                return tag.isEmpty
                    ? tr('Restored previous core', '已回滚到上一版本')
                    : 'Mihomo $tag';
              });
            },
            onValidateConfig: () => _runCoreAction(() async {
              await api.call('validate');
              return tr('Configuration is valid', '配置校验通过');
            }),
            onRestartCore: () => _runCoreAction(() async {
              await api.call('restart');
              return tr('Core restarted', '内核已重启');
            }),
            onOpenLogs: () => operate(() => api.call('open-logs')),
            onOpenFolder: () => operate(() => api.call('open-folder')),
            onLinkProfiles: () async {
              final path = await getDirectoryPath();
              if (path != null &&
                  await confirm(
                    tr(
                      'Use the selected catalog in place? Edits will be written to it. Choose ~/.config/clash to share one catalog with CFW 0.20.21 and ClashModern.',
                      '直接使用所选订阅目录并将编辑写入其中？选择 ~/.config/clash 可与 CFW 0.20.21、ClashModern 共用同一份订阅。',
                    ),
                  )) {
                await _runCoreAction(() async {
                  await api.call('link-folder', {'path': path});
                  return path;
                });
              }
            },
            onImportProfiles: () async {
              final path = await getDirectoryPath();
              if (path != null &&
                  await confirm(
                    tr(
                      'Import this catalog and back up the current list?',
                      '确定导入该订阅清单并备份当前清单吗？',
                    ),
                  )) {
                await _runCoreAction(() async {
                  await api.call('import-folder', {'path': path});
                  return path;
                });
              }
            },
            onFlushFakeIp: () => _runCoreAction(() async {
              await api.call('clear-fakeip');
              return tr('FakeIP cache flushed', 'FakeIP 缓存已清空');
            }),
            onFlushDns: () => _runCoreAction(() async {
              await api.call('clear-dns');
              return tr('DNS cache flushed', 'DNS 缓存已清空');
            }),
            subconverterAvailable: subconverterAvailable,
            subconverterRunning: subconverterRunning,
            onOpenSubconverter: () => _runCoreAction(() async {
              final res = Map<String, dynamic>.from(
                await api.call('subconverter-start', {'key': 'open'}) as Map,
              );
              subconverterRunning = res['running'] == true;
              subconverterUrl = (res['url'] ?? '').toString();
              return '${tr('Subconverter running at', '本地订阅转换已运行于')} $subconverterUrl';
            }),
            onStopSubconverter: () => _runCoreAction(() async {
              await api.call('subconverter-stop');
              subconverterRunning = false;
              subconverterUrl = '';
              return tr('Subconverter stopped', '本地订阅转换已停止');
            }),
            onLanguageChanged: (v) => setting('language', v),
          ),
        ),
      ],
    );
  }
}
