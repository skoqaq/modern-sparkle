import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../theme/theme.dart';

/// Bottom padding for mobile scroll areas inside shells that disable [SafeArea.bottom].
double cmMobileScrollBottom(BuildContext context, [double base = 24]) {
  return base + MediaQuery.paddingOf(context).bottom;
}

/// Clamp dialog content width for narrow Android widths (e.g. 320dp).
double cmDialogContentWidth(BuildContext context, double preferred) {
  final maxW = MediaQuery.sizeOf(context).width - 32;
  return preferred > maxW ? maxW : preferred;
}

class CmBrandMark extends StatelessWidget {
  const CmBrandMark({super.key, this.size = 24});

  final double size;

  @override
  Widget build(BuildContext context) {
    final tokens = CmTokens.of(context);
    return CustomPaint(
      size: Size.square(size),
      painter: _BrandPainter(
        accent: tokens.accentSignal,
        onAccent: tokens.inkOnAccent,
      ),
    );
  }
}

class _BrandPainter extends CustomPainter {
  const _BrandPainter({required this.accent, required this.onAccent});

  final Color accent;
  final Color onAccent;

  @override
  void paint(Canvas canvas, Size size) {
    final r = RRect.fromRectAndRadius(
      Offset.zero & size,
      Radius.circular(size.width * 0.22),
    );
    canvas.drawRRect(r, Paint()..color = accent);
    final w = size.width;
    final h = size.height;
    final stroke = Paint()
      ..color = onAccent
      ..style = PaintingStyle.stroke
      ..strokeWidth = (w * 0.11).clamp(1.6, 4.0)
      ..strokeJoin = StrokeJoin.round
      ..strokeCap = StrokeCap.round;
    final path = Path()
      ..moveTo(w * 0.50, h * 0.22)
      ..lineTo(w * 0.26, h * 0.52)
      ..lineTo(w * 0.50, h * 0.78)
      ..lineTo(w * 0.74, h * 0.52)
      ..close();
    canvas.drawPath(path, stroke);
  }

  @override
  bool shouldRepaint(_BrandPainter old) =>
      old.accent != accent || old.onAccent != onAccent;
}

class CmSurface extends StatelessWidget {
  const CmSurface({
    super.key,
    required this.child,
    this.padding,
    this.margin,
    this.radius,
    this.color,
    this.borderColor,
  });

  final Widget child;
  final EdgeInsetsGeometry? padding;
  final EdgeInsetsGeometry? margin;
  final double? radius;
  final Color? color;
  final Color? borderColor;

  @override
  Widget build(BuildContext context) {
    final tokens = CmTokens.of(context);
    final br = BorderRadius.circular(radius ?? tokens.surfaceRadius);
    return Container(
      margin: margin,
      decoration: BoxDecoration(
        borderRadius: br,
        boxShadow: tokens.surfaceShadows,
      ),
      child: Material(
        color: color ?? tokens.bgSurface,
        shape: RoundedRectangleBorder(
          borderRadius: br,
          side: borderColor != null
              ? BorderSide(color: borderColor!)
              : BorderSide.none,
        ),
        clipBehavior: Clip.antiAlias,
        child: padding != null
            ? Padding(padding: padding!, child: child)
            : child,
      ),
    );
  }
}

class CmPageHeader extends StatelessWidget {
  const CmPageHeader({
    super.key,
    required this.child,
    this.horizontalPadding = 20,
    this.height = CmTheme.pageHeaderHeight,
  });

  final Widget child;
  final double horizontalPadding;
  final double height;

  @override
  Widget build(BuildContext context) {
    final tokens = CmTokens.of(context);
    return Container(
      // Grow with large-font content instead of clipping it: the fixed
      // design height acts as the minimum.
      constraints: BoxConstraints(minHeight: height),
      width: double.infinity,
      padding: EdgeInsets.symmetric(horizontal: horizontalPadding),
      decoration: BoxDecoration(
        color: tokens.bgCanvas,
        border: Border(bottom: BorderSide(color: tokens.border)),
      ),
      alignment: Alignment.centerLeft,
      child: child,
    );
  }
}

class CmSwitch extends StatefulWidget {
  const CmSwitch({
    super.key,
    required this.value,
    required this.onChanged,
    this.label,
    this.compact = false,
  });

  final bool value;
  final VoidCallback? onChanged;
  final String? label;
  final bool compact;

  @override
  State<CmSwitch> createState() => _CmSwitchState();
}

class _CmSwitchState extends State<CmSwitch> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final tokens = CmTokens.of(context);
    final trackColor = widget.value ? tokens.accentSignal : tokens.secondary;
    final android = Platform.isAndroid;
    final minHeight = widget.compact ? (android ? 48.0 : 32.0) : 48.0;
    final showFocusRing =
        _focused &&
        FocusManager.instance.highlightMode == FocusHighlightMode.traditional;
    return Semantics(
      label: widget.label,
      enabled: widget.onChanged != null,
      toggled: widget.value,
      button: true,
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          onTap: widget.onChanged,
          onFocusChange: (f) {
            if (_focused != f && mounted) setState(() => _focused = f);
          },
          borderRadius: BorderRadius.circular(14),
          child: ConstrainedBox(
            constraints: BoxConstraints(minWidth: 44, minHeight: minHeight),
            child: Align(
              alignment: Alignment.centerRight,
              widthFactor: 1,
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 140),
                width: 38,
                height: 22,
                padding: const EdgeInsets.symmetric(horizontal: 3),
                decoration: BoxDecoration(
                  color: widget.onChanged == null
                      ? trackColor.withValues(alpha: 0.45)
                      : trackColor,
                  borderRadius: BorderRadius.circular(12),
                  border: showFocusRing
                      ? Border.all(color: tokens.inkPrimary, width: 1.5)
                      : null,
                ),
                alignment:
                    widget.value ? Alignment.centerRight : Alignment.centerLeft,
                child: Container(
                  width: 16,
                  height: 16,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: tokens.inkOnAccent,
                  ),
                  alignment: Alignment.center,
                  child: Icon(
                    widget.value ? Icons.check : Icons.close,
                    size: 11,
                    color: widget.value ? tokens.accentSignal : tokens.inkMuted,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class CmStatusCapsule extends StatelessWidget {
  const CmStatusCapsule({
    super.key,
    required this.booting,
    required this.connected,
    required this.systemProxy,
    required this.tunActive,
    required this.modeLabel,
    required this.hasError,
    required this.zh,
    this.onToggleProxy,
    this.onCycleMode,
    this.onTapAlert,
  });

  final bool booting;
  final bool connected;
  final bool systemProxy;
  final bool tunActive;
  final String modeLabel;
  final bool hasError;
  final bool zh;
  final VoidCallback? onToggleProxy;
  final VoidCallback? onCycleMode;
  final VoidCallback? onTapAlert;

  @override
  Widget build(BuildContext context) {
    final tokens = CmTokens.of(context);
    final coreColor = booting
        ? tokens.caution
        : connected
        ? tokens.accentSignal
        : tokens.error;
    final coreText = booting
        ? (zh ? '连接中' : 'Connecting')
        : connected
        ? (zh ? '运行中' : 'Running')
        : (zh ? '未连接' : 'Stopped');
    final proxyText = tunActive
        ? 'TUN'
        : systemProxy
        ? (zh ? '代理开' : 'Proxy')
        : (zh ? '代理关' : 'Off');
    final proxyColor = tunActive
        ? const Color(0xFF16A34A)
        : systemProxy
        ? const Color(0xFF3482FF)
        : tokens.inkMuted;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
      decoration: BoxDecoration(
        color: tokens.bgSurface,
        borderRadius: BorderRadius.circular(CmTheme.controlRadius),
        border: Border.all(
          color: hasError ? tokens.error.withValues(alpha: 0.5) : tokens.border,
        ),
      ),
      child: Wrap(
        spacing: 4,
        runSpacing: 4,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Semantics(
            label: zh ? '核心状态：$coreText' : 'Core status: $coreText',
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (booting)
                  SizedBox(
                    width: 8,
                    height: 8,
                    child: CircularProgressIndicator(
                      strokeWidth: 1.5,
                      color: coreColor,
                    ),
                  )
                else
                  Icon(Icons.circle, size: 8, color: coreColor),
                const SizedBox(width: 4),
                Text(
                  coreText,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    color: coreColor,
                  ),
                ),
              ],
            ),
          ),
          _CapsuleChip(
            label: proxyText,
            color: proxyColor,
            onTap: connected ? onToggleProxy : null,
          ),
          _CapsuleChip(
            label: modeLabel,
            color: tokens.inkPrimary,
            onTap: connected ? onCycleMode : null,
          ),
          if (hasError)
            _CapsuleChip(
              label: zh ? '异常' : 'Alert',
              color: tokens.error,
              onTap: onTapAlert,
            ),
        ],
      ),
    );
  }
}

class _CapsuleChip extends StatelessWidget {
  const _CapsuleChip({
    required this.label,
    required this.color,
    this.onTap,
  });

  final String label;
  final Color color;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final child = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
      child: Text(
        label,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          fontSize: 10.5,
          fontWeight: FontWeight.w500,
          color: color,
        ),
      ),
    );
    return Material(
      color: color.withValues(alpha: 0.12),
      borderRadius: BorderRadius.circular(4),
      clipBehavior: Clip.antiAlias,
      child: onTap == null
          ? child
          : InkWell(onTap: onTap, child: child),
    );
  }
}

class CmInlineAlertBar extends StatefulWidget {
  const CmInlineAlertBar({
    super.key,
    required this.categoryLabel,
    required this.summary,
    this.detail = '',
    required this.zh,
    required this.onRetry,
    required this.onViewLogs,
    required this.onExportDiagnostics,
    this.onDismiss,
  });

  final String categoryLabel;
  final String summary;
  final String detail;
  final bool zh;
  final VoidCallback onRetry;
  final VoidCallback onViewLogs;
  final VoidCallback onExportDiagnostics;
  final VoidCallback? onDismiss;

  @override
  State<CmInlineAlertBar> createState() => _CmInlineAlertBarState();
}

class _CmInlineAlertBarState extends State<CmInlineAlertBar> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final tokens = CmTokens.of(context);
    final hasDetail =
        widget.detail.trim().isNotEmpty && widget.detail.trim() != widget.summary.trim();
    return Semantics(
      liveRegion: true,
      child: Container(
        decoration: BoxDecoration(
          color: tokens.errorContainer,
          border: Border(
            bottom: BorderSide(color: tokens.error.withValues(alpha: 0.45)),
          ),
        ),
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Icon(Icons.error_outline, size: 16, color: tokens.error),
                const SizedBox(width: 6),
                CmPillBadge(
                  label: widget.categoryLabel,
                  color: tokens.error,
                  backgroundColor: tokens.error.withValues(alpha: 0.14),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    widget.summary,
                    maxLines: _expanded ? 6 : 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w500,
                      color: tokens.error,
                    ),
                  ),
                ),
                if (hasDetail)
                  IconButton(
                    tooltip: _expanded
                        ? (widget.zh ? '收起详情' : 'Collapse')
                        : (widget.zh ? '展开详情' : 'Details'),
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints.tightFor(
                      width: 28,
                      height: 28,
                    ),
                    icon: Icon(
                      _expanded ? Icons.expand_less : Icons.expand_more,
                      size: 16,
                      color: tokens.error,
                    ),
                    onPressed: () => setState(() => _expanded = !_expanded),
                  ),
                if (widget.onDismiss != null)
                  IconButton(
                    tooltip: widget.zh ? '忽略' : 'Dismiss',
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints.tightFor(
                      width: 28,
                      height: 28,
                    ),
                    icon: Icon(Icons.close, size: 15, color: tokens.error),
                    onPressed: widget.onDismiss,
                  ),
              ],
            ),
            if (_expanded && hasDetail) ...[
              const SizedBox(height: 6),
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 96),
                child: SingleChildScrollView(
                  child: SelectableText(
                    widget.detail,
                    style: TextStyle(fontSize: 12, color: tokens.inkPrimary),
                  ),
                ),
              ),
            ],
            const SizedBox(height: 6),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                CmActionButton(
                  label: widget.zh ? '重试' : 'Retry',
                  compact: true,
                  primary: true,
                  onPressed: widget.onRetry,
                ),
                CmActionButton(
                  label: widget.zh ? '看日志' : 'View Logs',
                  compact: true,
                  onPressed: widget.onViewLogs,
                ),
                CmActionButton(
                  label: widget.zh ? '导出诊断包' : 'Diagnostics',
                  compact: true,
                  onPressed: widget.onExportDiagnostics,
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class CmPillBadge extends StatelessWidget {
  const CmPillBadge({
    super.key,
    required this.label,
    this.color,
    this.backgroundColor,
    this.borderColor,
    this.tabular = false,
    this.maxTextScale,
  });

  final String label;
  final Color? color;
  final Color? backgroundColor;
  final Color? borderColor;
  final bool tabular;

  /// Optional cap for large text scales so metadata pills stay compact
  /// while body text keeps scaling fully.
  final double? maxTextScale;

  @override
  Widget build(BuildContext context) {
    final tokens = CmTokens.of(context);
    final fg = color ?? tokens.inkMuted;
    final style = TextStyle(
      fontSize: 11,
      fontWeight: FontWeight.w500,
      color: fg,
    );
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: backgroundColor ?? fg.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(CmTheme.controlRadius),
        border: borderColor != null ? Border.all(color: borderColor!) : null,
      ),
      child: Text(
        label,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        textScaler: maxTextScale == null
            ? null
            : MediaQuery.textScalerOf(context)
                  .clamp(maxScaleFactor: maxTextScale!),
        style: tabular ? CmTheme.tabular(style) : style,
      ),
    );
  }
}

class CmActionButton extends StatelessWidget {
  const CmActionButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.primary = false,
    this.danger = false,
    this.icon,
    this.compact = false,
  });

  final String label;
  final VoidCallback? onPressed;
  final bool primary;
  final bool danger;
  final IconData? icon;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final tokens = CmTokens.of(context);
    final bg = primary
        ? tokens.accentSignal
        : danger
        ? tokens.error.withValues(alpha: 0.10)
        : tokens.bgSurface;
    final fg = primary
        ? tokens.inkOnAccent
        : danger
        ? tokens.error
        : tokens.inkPrimary;
    final sideColor = primary
        ? tokens.accentSignal
        : danger
        ? tokens.error.withValues(alpha: 0.45)
        : tokens.border;

    final android = Platform.isAndroid;
    final minH = compact ? (android ? 48 : 32) : 38;
    return OutlinedButton(
      style: OutlinedButton.styleFrom(
        elevation: 0,
        backgroundColor: bg,
        foregroundColor: fg,
        disabledBackgroundColor: primary
            ? bg.withValues(alpha: 0.45)
            : bg.withValues(alpha: 0.6),
        disabledForegroundColor: fg.withValues(alpha: 0.65),
        side: BorderSide(
          color: onPressed == null
              ? sideColor.withValues(alpha: 0.45)
              : sideColor,
        ),
        minimumSize: Size(0, minH.toDouble()),
        padding: EdgeInsets.symmetric(
          horizontal: compact ? 10 : 14,
          vertical: compact ? 6 : 8,
        ),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(CmTheme.controlRadius),
        ),
      ),
      onPressed: onPressed,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[Icon(icon, size: 15), const SizedBox(width: 6)],
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: compact ? 12.5 : 13.5,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class CmEmptyState extends StatelessWidget {
  const CmEmptyState({
    super.key,
    required this.icon,
    required this.title,
    required this.subtitle,
    this.actionLabel,
    this.onAction,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final String? actionLabel;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    final tokens = CmTokens.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 380),
          child: CmSurface(
            padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 22),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, size: 32, color: tokens.inkMuted),
                const SizedBox(height: 12),
                Text(
                  title,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                    color: tokens.inkPrimary,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  subtitle,
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 13, color: tokens.inkMuted),
                ),
                if (actionLabel != null && onAction != null) ...[
                  const SizedBox(height: 14),
                  CmActionButton(
                    label: actionLabel!,
                    onPressed: onAction,
                    primary: true,
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class CmSegmentedSelect<T> extends StatefulWidget {
  const CmSegmentedSelect({
    super.key,
    required this.value,
    required this.items,
    required this.label,
    required this.onChanged,
    this.dropdown = false,
    this.height,
  });

  final T value;
  final List<T> items;
  final String Function(T) label;
  final ValueChanged<T>? onChanged;
  final bool dropdown;

  /// Item height for the segmented variant and button height for the
  /// dropdown variant. Defaults keep the desktop-compact 28/32 sizes;
  /// mobile surfaces pass >= 44 to honour the 48dp touch-target budget.
  final double? height;

  @override
  State<CmSegmentedSelect<T>> createState() => _CmSegmentedSelectState<T>();
}

class _CmSegmentedSelectState<T> extends State<CmSegmentedSelect<T>> {
  final _trigger = FocusNode(debugLabel: 'CmSelect');

  @override
  void dispose() {
    _trigger.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.items.isEmpty) return const SizedBox.shrink();
    final tokens = CmTokens.of(context);
    final selectedIdx = widget.items.indexOf(widget.value);
    final selected = selectedIdx < 0
        ? widget.items.first
        : widget.items[selectedIdx];
    final enabled = widget.onChanged != null;

    Widget buildDropdown() {
      return MenuAnchor(
        childFocusNode: _trigger,
        style: MenuStyle(
          elevation: const WidgetStatePropertyAll(0),
          backgroundColor: WidgetStatePropertyAll(tokens.bgSurface),
          surfaceTintColor: const WidgetStatePropertyAll(Colors.transparent),
          shape: WidgetStatePropertyAll(
            RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(CmTheme.controlRadius),
              side: BorderSide(color: tokens.border),
            ),
          ),
        ),
        menuChildren: [
          for (final item in widget.items)
            MenuItemButton(
              onPressed: enabled ? () => widget.onChanged!(item) : null,
              leadingIcon: SizedBox(
                width: 16,
                child: item == selected
                    ? Icon(Icons.check, size: 15, color: tokens.accentSignal)
                    : null,
              ),
              child: Text(
                widget.label(item),
                style: TextStyle(fontSize: 13, color: tokens.inkPrimary),
              ),
            ),
        ],
        builder: (_, menu, _) => SizedBox(
          height: widget.height ?? 32,
          child: OutlinedButton(
            focusNode: _trigger,
            style: OutlinedButton.styleFrom(
              elevation: 0,
              backgroundColor: tokens.bgSurface,
              foregroundColor: tokens.inkPrimary,
              side: BorderSide(color: tokens.border),
              minimumSize: Size(72, widget.height ?? 32),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(CmTheme.controlRadius),
              ),
            ),
            onPressed: enabled
                ? () => menu.isOpen ? menu.close() : menu.open()
                : null,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Flexible(
                  child: Text(
                    widget.label(selected),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 13),
                  ),
                ),
                const SizedBox(width: 4),
                Icon(
                  menu.isOpen ? Icons.arrow_drop_up : Icons.arrow_drop_down,
                  size: 16,
                  color: tokens.inkMuted,
                ),
              ],
            ),
          ),
        ),
      );
    }

    if (widget.dropdown) return buildDropdown();

    return LayoutBuilder(
      builder: (context, constraints) {
        final style = TextStyle(fontSize: 13, color: tokens.inkPrimary);
        final painter = TextPainter(
          textDirection: Directionality.of(context),
          textScaler: MediaQuery.textScalerOf(context),
          maxLines: 1,
        );
        final widths = <double>[];
        for (final item in widget.items) {
          painter.text = TextSpan(text: widget.label(item), style: style);
          painter.layout();
          widths.add((painter.width.ceilToDouble() + 18).clamp(48.0, 220.0));
        }
        painter.dispose();

        final totalWidth = widths.fold(0.0, (a, b) => a + b) + 4;
        if (totalWidth > constraints.maxWidth) return buildDropdown();

        return Container(
          padding: const EdgeInsets.all(3),
          decoration: BoxDecoration(
            color: tokens.secondaryVariant,
            borderRadius: BorderRadius.circular(CmTheme.trackRadius),
            border: Border.all(color: tokens.border),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final (i, item) in widget.items.indexed)
                Material(
                  color: i == selectedIdx
                      ? tokens.accentSignal
                      : Colors.transparent,
                  borderRadius: BorderRadius.circular(
                    CmTheme.controlRadius - 1,
                  ),
                  child: InkWell(
                    onTap: enabled ? () => widget.onChanged!(item) : null,
                    borderRadius: BorderRadius.circular(
                      CmTheme.controlRadius - 1,
                    ),
                    child: Container(
                      width: widths[i],
                      height: widget.height ?? 28,
                      alignment: Alignment.center,
                      child: Text(
                        widget.label(item),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: i == selectedIdx
                              ? FontWeight.w600
                              : FontWeight.w400,
                          color: i == selectedIdx
                              ? tokens.inkOnAccent
                              : tokens.inkPrimary,
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }
}

class CmSearchField extends StatelessWidget {
  const CmSearchField({
    super.key,
    required this.controller,
    required this.hint,
    required this.onChanged,
    this.onSubmitted,
    this.height = 36,
    this.trailing,
  });

  final TextEditingController controller;
  final String hint;
  final ValueChanged<String> onChanged;
  final ValueChanged<String>? onSubmitted;
  final double height;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final tokens = CmTokens.of(context);
    return SizedBox(
      height: height,
      child: TextField(
        controller: controller,
        onChanged: onChanged,
        onSubmitted: onSubmitted,
        textAlignVertical: TextAlignVertical.center,
        style: TextStyle(fontSize: 13.5, color: tokens.inkPrimary),
        decoration: InputDecoration(
          isDense: true,
          filled: true,
          fillColor: tokens.bgSurface,
          hintText: hint,
          hintStyle: TextStyle(fontSize: 13.5, color: tokens.inkMuted),
          prefixIcon: Icon(Icons.search, size: 16, color: tokens.inkMuted),
          prefixIconConstraints: const BoxConstraints(
            minWidth: 32,
            maxWidth: 32,
          ),
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 8,
            vertical: 0,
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
            builder: (_, v, _) {
              if (v.text.isEmpty && trailing == null) {
                return const SizedBox.shrink();
              }
              return Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (v.text.isNotEmpty)
                    IconButton(
                      tooltip:
                          Localizations.localeOf(context).languageCode == 'zh'
                          ? '清除'
                          : 'Clear',
                      padding: EdgeInsets.zero,
                      constraints: const BoxConstraints.tightFor(
                        width: 28,
                        height: 28,
                      ),
                      icon: Icon(Icons.close, size: 15, color: tokens.inkMuted),
                      onPressed: () {
                        controller.clear();
                        onChanged('');
                      },
                    ),
                  ?trailing,
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}

class CmSectionNavigator extends StatefulWidget {
  const CmSectionNavigator({
    super.key,
    required this.labels,
    required this.onSelected,
    this.expandedWidth = 112,
    this.activeIndex = -1,
    this.topOffset = 8,
  });

  final List<String> labels;
  final ValueChanged<int> onSelected;
  final double expandedWidth;
  final int activeIndex;
  final double topOffset;

  @override
  State<CmSectionNavigator> createState() => _CmSectionNavigatorState();
}

class _CmSectionNavigatorState extends State<CmSectionNavigator> {
  static final _leadingPunct = RegExp(r'^[^\p{L}\p{N}]+', unicode: true);
  bool _open = false;
  int _hovered = -1;
  final _scroll = ScrollController();

  @override
  void didUpdateWidget(covariant CmSectionNavigator oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Keep the active group visible in the collapsed rail, matching the
    // original CFW navigator.
    if (widget.activeIndex != oldWidget.activeIndex &&
        widget.activeIndex >= 0 &&
        _scroll.hasClients) {
      final target = (widget.activeIndex * 18.0 - 40.0).clamp(
        0.0,
        _scroll.position.maxScrollExtent,
      );
      _scroll.animateTo(
        target,
        duration: const Duration(milliseconds: 120),
        curve: Curves.easeOut,
      );
    }
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final tokens = CmTokens.of(context);
    // Original CFW geometry: a 20px collapsed rail held 18px away from the
    // window edge so the scrollbar never overlaps it.
    return Positioned(
      top: widget.topOffset,
      bottom: 8,
      right: _open ? 0 : 18,
      width: _open ? widget.expandedWidth : 20,
      child: Center(
        child: MouseRegion(
          onEnter: (_) => setState(() => _open = true),
          onExit: (_) => setState(() {
            _open = false;
            _hovered = -1;
          }),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 160),
            curve: Curves.easeOut,
            decoration: BoxDecoration(
              color: _open ? tokens.bgSurface : Colors.transparent,
              border: _open
                  ? Border(left: BorderSide(color: tokens.divider))
                  : null,
            ),
            child: SingleChildScrollView(
              controller: _scroll,
              primary: false,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (final (i, label) in widget.labels.indexed)
                    MouseRegion(
                      onEnter: (_) => setState(() => _hovered = i),
                      onExit: (_) {
                        if (_hovered == i) setState(() => _hovered = -1);
                      },
                      child: Semantics(
                        label: label,
                        button: true,
                        selected: widget.activeIndex == i,
                        child: InkWell(
                          onTap: () => widget.onSelected(i),
                          child: Container(
                            width: double.infinity,
                            alignment: _open
                                ? Alignment.centerLeft
                                : Alignment.center,
                            padding: EdgeInsets.symmetric(
                              horizontal: _open ? 5 : 0,
                              vertical: 1,
                            ),
                            constraints: const BoxConstraints(minHeight: 18),
                            child: Text(
                              _open
                                  ? label
                                  : (label
                                            .replaceFirst(_leadingPunct, '')
                                            .characters
                                            .firstOrNull ??
                                        ''),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: _hovered == i
                                    ? FontWeight.w700
                                    : FontWeight.w400,
                                letterSpacing: 0,
                                color: _hovered == i
                                    ? tokens.inkPrimary
                                    : widget.activeIndex == i
                                    ? tokens.accentSignal.withValues(
                                        alpha: _open ? 1 : 0.85,
                                      )
                                    : tokens.inkMuted,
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
    );
  }
}

Future<bool> showCmConfirm(
  BuildContext context, {
  required String message,
  String? title,
  required String confirmLabel,
  required String cancelLabel,
  bool danger = false,
}) async {
  return await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: title != null ? Text(title) : null,
          content: Text(message),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(cancelLabel),
            ),
            CmActionButton(
              label: confirmLabel,
              primary: !danger,
              danger: danger,
              onPressed: () => Navigator.pop(ctx, true),
            ),
          ],
        ),
      ) ??
      false;
}

Future<String?> showCmPrompt(
  BuildContext context, {
  required String title,
  required String initial,
  required String saveLabel,
  required String cancelLabel,
  bool multiline = false,
  bool monospace = false,
  double editorFontSize = 13,
}) async {
  final ctl = TextEditingController(text: initial);
  try {
    return await showDialog<String>(
      context: context,
      builder: (ctx) => CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.escape): () =>
              Navigator.pop(ctx),
        },
        child: AlertDialog(
          title: Text(title),
          content: SizedBox(
            width: cmDialogContentWidth(ctx, multiline ? 600 : 380),
            height: multiline
                ? (MediaQuery.sizeOf(ctx).height * 0.5).clamp(160.0, 420.0)
                : null,
            child: TextField(
              controller: ctl,
              autofocus: true,
              expands: multiline,
              textAlignVertical: multiline
                  ? TextAlignVertical.top
                  : TextAlignVertical.center,
              style: monospace || multiline
                  ? TextStyle(fontFamily: 'monospace', fontSize: editorFontSize)
                  : null,
              minLines: multiline ? null : 1,
              maxLines: multiline ? null : 1,
              onSubmitted: multiline ? null : (v) => Navigator.pop(ctx, v),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text(cancelLabel),
            ),
            CmActionButton(
              label: saveLabel,
              primary: true,
              onPressed: () => Navigator.pop(ctx, ctl.text),
            ),
          ],
        ),
      ),
    );
  } finally {
    ctl.dispose();
  }
}

Future<int?> showCmChoiceDialog(
  BuildContext context, {
  required String title,
  required List<String> items,
  String? detail,
  Widget? extra,
}) => showDialog<int>(
  context: context,
  builder: (ctx) => AlertDialog(
    title: Text(title),
    content: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 460),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (detail != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: SelectableText(detail),
              ),
            if (extra != null)
              Padding(padding: const EdgeInsets.only(bottom: 10), child: extra),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final (i, label) in items.indexed)
                  CmActionButton(
                    label: label,
                    primary: i == 0,
                    onPressed: () => Navigator.pop(ctx, i),
                  ),
              ],
            ),
          ],
        ),
      ),
    ),
  ),
);
