import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../core/app_state.dart';
import '../core/build_info.dart';
import '../i18n/strings.dart';
import '../theme/theme.dart';
import '../widgets/cm_widgets.dart';

class CoreView extends StatelessWidget {
  const CoreView({super.key, required this.app});

  final AppState app;

  @override
  Widget build(BuildContext context) {
    final s = S(app.zh);
    final tokens = CmTokens.of(context);
    final version = app.coreVersion;

    return LayoutBuilder(
      builder: (ctx, box) {
        final compact = box.maxWidth < CmTheme.mobileBreakpoint;
        final hPad = compact ? 14.0 : 24.0;

        return Column(
          children: [
            if (!compact)
              CmPageHeader(
                horizontalPadding: hPad,
                child: Row(
                  children: [
                    Text(
                      s.t('Core', '内核'),
                      style: Theme.of(ctx).textTheme.headlineSmall,
                    ),
                    const SizedBox(width: 12),
                    Flexible(
                      child: CmPillBadge(
                        label:
                            version.isEmpty ? 'Mihomo' : 'Mihomo $version',
                        tabular: true,
                        color: app.connected
                            ? tokens.accentSignal
                            : tokens.error,
                      ),
                    ),
                    const SizedBox(width: 8),
                    CmPillBadge(
                      label: app.connected
                          ? s.t('Running', '运行中')
                          : s.t('Stopped', '未运行'),
                      color: app.connected
                          ? tokens.accentSignal
                          : tokens.error,
                    ),
                  ],
                ),
              ),
            Expanded(
              child: ListView(
                padding: EdgeInsets.fromLTRB(hPad, 14, hPad, 24),
                children: [
                  Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 740),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          _coreCard(s, tokens),
                          const SizedBox(height: 12),
                          _maintenanceCard(ctx, s, tokens, compact),
                          if (!app.isAndroid) ...[
                            const SizedBox(height: 12),
                            _profilesFolderCard(ctx, s, tokens),
                          ],
                          const SizedBox(height: 12),
                          _subconverterCard(s, tokens),
                          const SizedBox(height: 12),
                          _languageCard(s, tokens),
                          const SizedBox(height: 12),
                          _aboutCard(s, tokens),
                        ],
                      ),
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

  Widget _statusLine(S s, CmTokens tokens) {
    if (app.coreStatusMessage.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
      child: Text(
        app.coreStatusMessage,
        style: TextStyle(
          fontSize: 12.5,
          color: app.coreStatusError ? tokens.error : tokens.accentSignal,
        ),
      ),
    );
  }

  Widget _coreCard(S s, CmTokens tokens) {
    return CmSurface(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    s.t('Mihomo core', 'Mihomo 内核'),
                    style: const TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                CmPillBadge(
                  label: app.coreVersion.isEmpty
                      ? s.t('Unknown version', '未知版本')
                      : app.coreVersion,
                  tabular: true,
                  color: app.connected
                      ? tokens.accentSignal
                      : tokens.inkMuted,
                ),
              ],
            ),
          ),
          _statusLine(s, tokens),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 6, 16, 12),
            child: Wrap(
              spacing: 10,
              runSpacing: 8,
              children: [
                CmActionButton(
                  label: s.t('Check updates', '检查更新'),
                  icon: Icons.search,
                  onPressed: app.busy ? null : app.checkCoreUpdates,
                ),
                if (app.availableCoreTag != null)
                  CmActionButton(
                    label: s.t('Install update', '安装更新'),
                    primary: true,
                    icon: Icons.download_outlined,
                    onPressed: app.busy ? null : app.installCoreUpdate,
                  ),
                CmActionButton(
                  label: s.t('Rollback', '回滚'),
                  icon: Icons.undo,
                  onPressed: app.busy ? null : app.rollbackCore,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _maintenanceCard(
    BuildContext context,
    S s,
    CmTokens tokens,
    bool compact,
  ) {
    return CmSurface(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
            child: Text(
              s.t('Maintenance', '维护'),
              style: const TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          _row(
            context,
            s.t('Validate Config', '校验配置'),
            Icons.fact_check_outlined,
            s.t('Validate', '校验'),
            app.validateConfig,
          ),
          const Divider(height: 1),
          _row(
            context,
            s.t('Restart Core', '重启内核'),
            Icons.restart_alt,
            s.t('Restart', '重启'),
            app.restartCore,
          ),
          if (!app.isAndroid) ...[
            const Divider(height: 1),
            _row(
              context,
              s.t('Open Logs', '打开日志'),
              Icons.article_outlined,
              s.t('Open', '打开'),
              () => app.operate(() => app.core.call('open-logs')),
            ),
            const Divider(height: 1),
            _row(
              context,
              s.t('Open Config Folder', '打开配置目录'),
              Icons.folder_outlined,
              s.t('Open', '打开'),
              () => app.operate(() => app.core.call('open-folder')),
            ),
          ],
          const Divider(height: 1),
          _row(
            context,
            s.t('Flush FakeIP', '清空 FakeIP'),
            Icons.remove_circle_outline,
            s.t('Flush', '清空'),
            app.flushFakeIp,
          ),
          const Divider(height: 1),
          _row(
            context,
            s.t('Flush DNS', '清空 DNS'),
            Icons.dns_outlined,
            s.t('Flush', '清空'),
            app.flushDns,
          ),
        ],
      ),
    );
  }

  Widget _profilesFolderCard(BuildContext context, S s, CmTokens tokens) {
    return CmSurface(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
            child: Text(
              s.t('Profiles Folder', '配置目录'),
              style: const TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          _row(
            context,
            s.t('Link Folder', '链接目录'),
            Icons.link,
            s.t('Choose', '选择'),
            () async {
              final path = await app.shell.pickDirectory();
              if (path != null) {
                await app.operate(
                  () => app.core.call('link-folder', {'path': path}),
                );
              }
            },
          ),
          const Divider(height: 1),
          _row(
            context,
            s.t('Import Folder', '导入目录'),
            Icons.folder_open,
            s.t('Choose', '选择'),
            () async {
              final path = await app.shell.pickDirectory();
              if (path != null) {
                await app.operate(
                  () => app.core.call('import-folder', {'path': path}),
                );
              }
            },
          ),
        ],
      ),
    );
  }

  Widget _subconverterCard(S s, CmTokens tokens) {
    final running = app.subconverterRunning;
    return CmSurface(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    s.t('Subscription Converter', '订阅转换服务'),
                    style: const TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                CmPillBadge(
                  label: running
                      ? s.t('Running', '运行中')
                      : app.subconverterAvailable
                          ? s.t('Stopped', '未运行')
                          : s.t('Not installed', '未安装'),
                  color: running
                      ? tokens.accentSignal
                      : app.subconverterAvailable
                          ? tokens.inkMuted
                          : tokens.caution,
                ),
              ],
            ),
          ),
          if (app.subconverterUrl.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Text(
                app.subconverterUrl,
                style: CmTheme.tabular(
                  TextStyle(fontSize: 12, color: tokens.inkMuted),
                ),
              ),
            ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
            child: Wrap(
              spacing: 10,
              runSpacing: 8,
              children: [
                CmActionButton(
                  label: s.t('Start', '启动'),
                  icon: Icons.play_arrow,
                  onPressed: app.busy || !app.subconverterAvailable
                      ? null
                      : () => app.startSubconverter(open: false),
                ),
                CmActionButton(
                  label: s.t('Start and open', '启动并打开'),
                  primary: true,
                  icon: Icons.open_in_new,
                  onPressed: app.busy || !app.subconverterAvailable
                      ? null
                      : () => app.startSubconverter(open: true),
                ),
                CmActionButton(
                  label: s.t('Stop', '停止'),
                  danger: true,
                  onPressed: app.busy || !running ? null : app.stopSubconverter,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _languageCard(S s, CmTokens tokens) {
    return CmSurface(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
      child: Row(
        children: [
          Expanded(
            child: Text(
              s.t('Language', '语言'),
              style: const TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          CmSegmentedSelect<String>(
            value: app.zh ? 'zh-CN' : 'en',
            items: const ['en', 'zh-CN'],
            label: (v) => v == 'zh-CN' ? '简体中文' : 'English',
            onChanged: app.busy
                ? null
                : (v) => app.setSetting('language', v),
          ),
        ],
      ),
    );
  }

  Widget _aboutCard(S s, CmTokens tokens) {
    return CmSurface(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            s.t('About', '关于'),
            style: const TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            'ClashModern ${BuildInfo.displayVersion}',
            style: CmTheme.tabular(
              TextStyle(fontSize: 12.5, color: tokens.inkPrimary),
            ),
          ),
          const SizedBox(height: 4),
          Text(
            s.t(
              'Uses the MiSans typeface designed by Xiaomi, and Mihomo v1.19.34.',
              '使用小米设计的 MiSans 字体与 Mihomo v1.19.34 内核。',
            ),
            style: TextStyle(fontSize: 12, color: tokens.inkMuted),
          ),
        ],
      ),
    );
  }

  Widget _row(
    BuildContext context,
    String label,
    IconData icon,
    String actionLabel,
    Future<void> Function() onAction,
  ) {
    final tokens = CmTokens.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 6, 16, 6),
      child: Row(
        children: [
          Icon(icon, size: 16, color: tokens.inkMuted),
          const SizedBox(width: 10),
          Expanded(
            child: Text(label, style: const TextStyle(fontSize: 14)),
          ),
          CmActionButton(
            label: actionLabel,
            compact: true,
            onPressed: app.busy ? null : () => unawaited(onAction()),
          ),
        ],
      ),
    );
  }
}
