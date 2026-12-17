part of 'main.dart';

/// CFW's segmented SelectView, with an anchored list when its labels won't fit.
class CfwSelect<T> extends StatefulWidget {
  const CfwSelect({
    super.key,
    required this.value,
    required this.items,
    required this.label,
    required this.onChanged,
    this.dropdown = false,
  });

  final T value;
  final List<T> items;
  final String Function(T) label;
  final ValueChanged<T>? onChanged;
  final bool dropdown;

  @override
  State<CfwSelect<T>> createState() => _CfwSelectState<T>();
}

class _CfwSelectState<T> extends State<CfwSelect<T>> {
  final trigger = FocusNode(debugLabel: 'CFW choice');
  final activeItem = FocusNode(debugLabel: 'Current menu choice');
  bool segmentFocused = false;
  int get selectedIndex => widget.items.indexOf(widget.value);
  bool get enabled => widget.onChanged != null;

  @override
  void dispose() {
    trigger.dispose();
    activeItem.dispose();
    super.dispose();
  }

  void choose(int index) => widget.onChanged?.call(widget.items[index]);

  Widget dropdown(ThemeData theme, TextStyle style) {
    final index = selectedIndex;
    final selected = index < 0 ? widget.items.first : widget.items[index];
    return MenuAnchor(
      childFocusNode: trigger,
      consumeOutsideTap: false,
      onOpen: () => WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && activeItem.context != null) activeItem.requestFocus();
      }),
      style: MenuStyle(
        padding: const WidgetStatePropertyAll(
          EdgeInsets.symmetric(vertical: 4),
        ),
        backgroundColor: WidgetStatePropertyAll(theme.scaffoldBackgroundColor),
        surfaceTintColor: const WidgetStatePropertyAll(Colors.transparent),
        shape: WidgetStatePropertyAll(
          RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(4),
            side: BorderSide(color: theme.dividerColor),
          ),
        ),
      ),
      menuChildren: [
        for (final (i, value) in widget.items.indexed)
          MenuItemButton(
            key: ValueKey(value),
            focusNode: i == (index < 0 ? 0 : index) ? activeItem : null,
            style: MenuItemButton.styleFrom(
              minimumSize: const Size(96, 30),
              padding: const EdgeInsets.symmetric(horizontal: 10),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              visualDensity: VisualDensity.standard,
            ),
            onPressed: enabled ? () => choose(i) : null,
            leadingIcon: SizedBox(
              width: 16,
              child: i == index ? const Icon(Icons.check, size: 15) : null,
            ),
            child: Text(widget.label(value), style: style),
          ),
      ],
      builder: (context, menu, _) {
        void toggleMenu() {
          if (menu.isOpen) {
            menu.close();
          } else if (enabled) {
            menu.open();
          }
        }

        return CallbackShortcuts(
          bindings: {
            const SingleActivator(LogicalKeyboardKey.arrowDown): () {
              if (enabled) menu.open();
            },
            const SingleActivator(LogicalKeyboardKey.arrowUp): () {
              if (enabled) menu.open();
            },
          },
          child: TextButton(
            focusNode: trigger,
            style: TextButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              minimumSize: const Size(64, 26),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              visualDensity: VisualDensity.standard,
              foregroundColor: theme.colorScheme.onSurface,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(4),
                side: BorderSide(color: theme.dividerColor),
              ),
            ),
            onPressed: enabled ? toggleMenu : null,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Flexible(
                  child: Text(
                    widget.label(selected),
                    style: style,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                const SizedBox(width: 6),
                Icon(
                  menu.isOpen ? Icons.arrow_drop_up : Icons.arrow_drop_down,
                  size: 16,
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    if (widget.items.isEmpty) return const SizedBox.shrink();
    final theme = Theme.of(context);
    final style = DefaultTextStyle.of(context).style.copyWith(
      fontSize: 13,
      fontWeight: FontWeight.w400,
      letterSpacing: 0,
      color: theme.colorScheme.onSurface,
    );
    if (widget.dropdown) return dropdown(theme, style);
    return LayoutBuilder(
      builder: (context, constraints) {
        final measure = TextPainter(
          textDirection: Directionality.of(context),
          textScaler: MediaQuery.textScalerOf(context),
          maxLines: 1,
        );
        final widths = <double>[];
        for (final item in widget.items) {
          measure.text = TextSpan(text: widget.label(item), style: style);
          measure.layout();
          final width = measure.width.ceilToDouble() + 12;
          widths.add(width < 50 ? 50 : width);
        }
        measure.dispose();
        if (widths.fold(0.0, (total, width) => total + width) >
            constraints.maxWidth) {
          return dropdown(theme, style);
        }
        return Focus(
          focusNode: trigger,
          canRequestFocus: enabled,
          onFocusChange: (v) {
            if (mounted && v != segmentFocused) {
              setState(() => segmentFocused = v);
            }
          },
          onKeyEvent: (_, event) {
            if (event is KeyUpEvent || !enabled) return KeyEventResult.ignored;
            final i = selectedIndex < 0 ? 0 : selectedIndex;
            final next = switch (event.logicalKey) {
              LogicalKeyboardKey.arrowLeft => (i - 1) % widget.items.length,
              LogicalKeyboardKey.arrowRight => (i + 1) % widget.items.length,
              LogicalKeyboardKey.home => 0,
              LogicalKeyboardKey.end => widget.items.length - 1,
              _ => null,
            };
            if (next == null) return KeyEventResult.ignored;
            choose(next);
            return KeyEventResult.handled;
          },
          child: ClipRRect(
            borderRadius: BorderRadius.circular(6),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final (i, value) in widget.items.indexed)
                  Semantics(
                    selected: value == widget.value,
                    button: true,
                    enabled: enabled,
                    child: Material(
                      color: i == selectedIndex
                          ? const Color(0xff179bbb)
                          : i.isEven
                          ? const Color(0xffb8b2b3)
                          : const Color(0xffc7bfc0),
                      child: InkWell(
                        canRequestFocus: false,
                        onTap: enabled
                            ? () {
                                trigger.requestFocus();
                                choose(i);
                              }
                            : null,
                        child: Container(
                          width: widths[i],
                          alignment: Alignment.center,
                          height:
                              26 *
                              MediaQuery.textScalerOf(context).scale(13) /
                              13,
                          decoration:
                              segmentFocused &&
                                  i == selectedIndex &&
                                  FocusManager.instance.highlightMode ==
                                      FocusHighlightMode.traditional
                              ? BoxDecoration(
                                  border: Border.all(
                                    color: theme.colorScheme.onSurface
                                        .withValues(alpha: .65),
                                  ),
                                )
                              : null,
                          child: Text(
                            widget.label(value),
                            maxLines: 1,
                            style: style.copyWith(color: Colors.white),
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }
}
