import 'package:material_ui/material_ui.dart';

import '../core/app_state.dart';
import '../core/models.dart';
import '../core/protocol.dart';
import '../i18n/strings.dart';
import '../theme/theme.dart';
import '../widgets/cm_widgets.dart';

class RulesView extends StatefulWidget {
  const RulesView({super.key, required this.app, this.hideHeaderTitle = false});

  final AppState app;
  final bool hideHeaderTitle;

  @override
  State<RulesView> createState() => _RulesViewState();
}

class _RulesViewState extends State<RulesView> {
  final _searchCtrl = TextEditingController();
  List<Json>? _lastRulesRef;
  int _lastRulesLen = -1;
  String _lastNeedle = '';
  List<Json> _filteredCache = const [];

  @override
  void initState() {
    super.initState();
    _searchCtrl.text = widget.app.ruleSearch;
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final app = widget.app;
    final s = S(app.zh);
    final tokens = CmTokens.of(context);
    final needle = app.ruleSearch.trim().toLowerCase();
    if (!identical(app.rules, _lastRulesRef) ||
        app.rules.length != _lastRulesLen ||
        needle != _lastNeedle) {
      _lastRulesRef = app.rules;
      _lastRulesLen = app.rules.length;
      _lastNeedle = needle;
      _filteredCache = app.rules.where((r) {
        if (needle.isEmpty) return true;
        final t = (r['type'] ?? '').toString().toLowerCase();
        final p = (r['payload'] ?? '').toString().toLowerCase();
        final proxy = (r['proxy'] ?? '').toString().toLowerCase();
        return t.contains(needle) ||
            p.contains(needle) ||
            proxy.contains(needle);
      }).toList();
    }
    final filteredRules = _filteredCache;
    final providers = app.ruleProviders.entries.toList();
    final activeId = app.activeProfileId;

    return LayoutBuilder(
      builder: (ctx, box) {
        final compact = box.maxWidth < CmTheme.mobileBreakpoint;
        final hPad = compact ? 14.0 : 20.0;

        return Column(
          children: [
            CmPageHeader(
              horizontalPadding: hPad,
              height: compact ? 98 : CmTheme.pageHeaderHeight,
              child: compact
                  ? Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: CmSearchField(
                                controller: _searchCtrl,
                                hint: s.t('Filter rules', '筛选规则'),
                                onChanged: app.setRuleSearch,
                              ),
                            ),
                            const SizedBox(width: 8),
                            IconButton(
                              tooltip: s.t('Refresh', '刷新'),
                              onPressed: app.refreshRulesAndProviders,
                              icon: Icon(
                                Icons.refresh,
                                size: 19,
                                color: tokens.inkMuted,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 6),
                        LayoutBuilder(
                          builder: (ctx, inner) {
                            final countBadge = CmPillBadge(
                              label:
                                  '${filteredRules.length} ${s.t('Rules', '规则')}',
                              tabular: true,
                            );
                            final editBtn =
                                (activeId != null && activeId.isNotEmpty)
                                ? CmActionButton(
                                    label: s.t('Edit Profile Rules', '编辑配置规则'),
                                    compact: true,
                                    onPressed: () =>
                                        app.openProfileSectionsEditor(
                                          activeId,
                                          rulesView: true,
                                        ),
                                  )
                                : null;
                            // Large fonts can't share one line with the
                            // count badge on small phones; wrap instead.
                            if (inner.maxWidth <
                                340 * MediaQuery.textScalerOf(ctx).scale(1.0)) {
                              return Wrap(
                                spacing: 8,
                                runSpacing: 8,
                                crossAxisAlignment: WrapCrossAlignment.center,
                                children: [
                                  if (editBtn != null) editBtn,
                                  countBadge,
                                ],
                              );
                            }
                            return Row(
                              children: [
                                countBadge,
                                const Spacer(),
                                if (editBtn != null) editBtn,
                              ],
                            );
                          },
                        ),
                      ],
                    )
                  : Row(
                      children: [
                        if (!widget.hideHeaderTitle) ...[
                          Text(
                            s.t('Rules', '规则'),
                            style: Theme.of(ctx).textTheme.headlineSmall,
                          ),
                          const SizedBox(width: 10),
                        ],
                        CmPillBadge(
                          label: '${filteredRules.length}',
                          color: tokens.accentSignal,
                          tabular: true,
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: CmSearchField(
                            controller: _searchCtrl,
                            hint: s.t('Filter rules or targets', '筛选规则或出站策略'),
                            onChanged: app.setRuleSearch,
                          ),
                        ),
                        const SizedBox(width: 8),
                        IconButton(
                          tooltip: s.t('Refresh', '刷新'),
                          onPressed: app.refreshRulesAndProviders,
                          icon: Icon(
                            Icons.refresh,
                            size: 18,
                            color: tokens.inkMuted,
                          ),
                        ),
                        if (activeId != null && activeId.isNotEmpty) ...[
                          const SizedBox(width: 6),
                          CmActionButton(
                            label: s.t('Edit Profile Rules', '编辑配置规则'),
                            compact: true,
                            icon: Icons.edit_outlined,
                            onPressed: () => app.openProfileSectionsEditor(
                              activeId,
                              rulesView: true,
                            ),
                          ),
                        ],
                      ],
                    ),
            ),
            if (providers.isNotEmpty)
              Container(
                width: double.infinity,
                padding: EdgeInsets.fromLTRB(hPad, 10, hPad, 10),
                decoration: BoxDecoration(
                  color: tokens.bgRail.withValues(alpha: 0.45),
                  border: Border(bottom: BorderSide(color: tokens.border)),
                ),
                child: Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      s.t('Rule Providers', '规则提供者'),
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        color: tokens.inkMuted,
                      ),
                    ),
                    for (final entry in providers)
                      InkWell(
                        onTap: () => app.operate(() async {
                          await app.core.refreshRuleProvider(name: entry.key);
                          await app.refreshRulesAndProviders();
                        }),
                        borderRadius: BorderRadius.circular(
                          CmTheme.controlRadius,
                        ),
                        child: CmSurface(
                          radius: CmTheme.controlRadius,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 4,
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Flexible(
                                child: Text(
                                  entry.key,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.w500,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 6),
                              Text(
                                '${entry.value['ruleCount'] ?? 0}',
                                style: CmTheme.tabular(
                                  TextStyle(
                                    fontSize: 11.5,
                                    color: tokens.inkMuted,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 4),
                              Icon(
                                Icons.refresh,
                                size: 13,
                                color: tokens.accentSignal,
                              ),
                            ],
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            Expanded(
              child: filteredRules.isEmpty
                  ? CmEmptyState(
                      icon: Icons.rule,
                      title: s.t('No active rules loaded', '未加载活跃规则'),
                      subtitle: s.t(
                        'Check your active profile or switch from Direct mode.',
                        '请检查当前配置，或从直连模式切换至规则模式。',
                      ),
                      actionLabel: needle.isNotEmpty
                          ? s.t('Clear filter', '清空筛选')
                          : (activeId != null && activeId.isNotEmpty
                                ? s.t('Edit Profile Rules', '编辑配置规则')
                                : null),
                      onAction: needle.isNotEmpty
                          ? () {
                              _searchCtrl.clear();
                              app.setRuleSearch('');
                            }
                          : (activeId != null && activeId.isNotEmpty
                                ? () => app.openProfileSectionsEditor(
                                    activeId,
                                    rulesView: true,
                                  )
                                : null),
                    )
                  : ListView.builder(
                      padding: EdgeInsets.only(
                        bottom: cmMobileScrollBottom(context, 16),
                      ),
                      itemCount: filteredRules.length,
                      itemBuilder: (_, i) {
                        final r = filteredRules[i];
                        final type = (r['type'] ?? '').toString();
                        final payload = (r['payload'] ?? '').toString();
                        final proxy = (r['proxy'] ?? '').toString();
                        final size = r['size'];
                        return Container(
                          padding: EdgeInsets.symmetric(
                            horizontal: hPad,
                            vertical: 9,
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
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      payload.isEmpty ? type : payload,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        fontSize: 13.5,
                                        fontWeight: FontWeight.w500,
                                      ),
                                    ),
                                    const SizedBox(height: 2),
                                    Row(
                                      children: [
                                        Flexible(
                                          child: Text(
                                            type,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: TextStyle(
                                              fontSize: 11.5,
                                              color: tokens.inkMuted,
                                            ),
                                          ),
                                        ),
                                        if (size != null &&
                                            size.toString() != '-1') ...[
                                          const SizedBox(width: 8),
                                          Text(
                                            '$size',
                                            style: CmTheme.tabular(
                                              TextStyle(
                                                fontSize: 11.5,
                                                color: tokens.inkMuted,
                                              ),
                                            ),
                                          ),
                                        ],
                                      ],
                                    ),
                                  ],
                                ),
                              ),
                              const SizedBox(width: 10),
                              ConstrainedBox(
                                constraints: BoxConstraints(
                                  maxWidth: compact ? 150 : 240,
                                ),
                                child: CmPillBadge(
                                  label: proxy,
                                  color: proxy == 'REJECT'
                                      ? tokens.error
                                      : tokens.accentSignal,
                                ),
                              ),
                            ],
                          ),
                        );
                      },
                    ),
            ),
          ],
        );
      },
    );
  }
}
