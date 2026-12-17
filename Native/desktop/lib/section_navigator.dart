part of 'main.dart';

class CfwSectionNavigator extends StatefulWidget {
  const CfwSectionNavigator({
    super.key,
    required this.labels,
    required this.onSelected,
    this.expandedWidth = 100,
    this.activeIndex = -1,
    this.topOffset = 0,
  });
  final List<String> labels;
  final ValueChanged<int> onSelected;
  final double expandedWidth;
  final int activeIndex;
  final double topOffset;
  @override
  State<CfwSectionNavigator> createState() => _CfwSectionNavigatorState();
}

class _CfwSectionNavigatorState extends State<CfwSectionNavigator> {
  bool open = false;
  int hoveredIndex = -1;
  final ScrollController _scroll = ScrollController();

  @override
  void didUpdateWidget(covariant CfwSectionNavigator oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.activeIndex != oldWidget.activeIndex &&
        widget.activeIndex >= 0 &&
        _scroll.hasClients) {
      final target = (widget.activeIndex * 20.0 - 40.0).clamp(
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
    final theme = Theme.of(context);
    final dark = theme.brightness == Brightness.dark;
    final selectedColor = dark
        ? const Color(0xff00aa00)
        : const Color(0xff41b883);
    return Positioned(
      top: widget.topOffset,
      bottom: 0,
      right: open ? 0 : 18,
      width: open ? widget.expandedWidth : 20,
      child: Center(
        child: Focus(
          onFocusChange: (f) {
            if (open != f) setState(() => open = f);
          },
          child: MouseRegion(
            onEnter: (_) => setState(() => open = true),
            onExit: (_) => setState(() {
              open = false;
              hoveredIndex = -1;
            }),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 160),
              curve: Curves.easeOut,
              decoration: BoxDecoration(
                color: open
                    ? theme.scaffoldBackgroundColor
                    : Colors.transparent,
                border: open
                    ? Border(left: BorderSide(color: theme.dividerColor))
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
                        onEnter: (_) {
                          if (hoveredIndex != i) {
                            setState(() => hoveredIndex = i);
                          }
                        },
                        onExit: (_) {
                          if (hoveredIndex == i) {
                            setState(() => hoveredIndex = -1);
                          }
                        },
                        child: InkWell(
                          onTap: () => widget.onSelected(i),
                          child: Semantics(
                            label: label,
                            excludeSemantics: true,
                            button: true,
                            child: Container(
                              width: double.infinity,
                              alignment: open
                                  ? Alignment.centerLeft
                                  : Alignment.center,
                              padding: EdgeInsets.symmetric(
                                horizontal: open ? 5 : 0,
                                vertical: 1,
                              ),
                              constraints: const BoxConstraints(minHeight: 18),
                              child: Text(
                                open
                                    ? label
                                    : label
                                              .replaceFirst(
                                                RegExp(
                                                  r'^[^\p{L}\p{N}]+',
                                                  unicode: true,
                                                ),
                                                '',
                                              )
                                              .characters
                                              .firstOrNull ??
                                          '',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: hoveredIndex == i
                                      ? FontWeight.w700
                                      : FontWeight.w400,
                                  letterSpacing: 0,
                                  color: hoveredIndex == i
                                      ? theme.colorScheme.onSurface
                                      : widget.activeIndex == i
                                      ? selectedColor.withValues(
                                          alpha: open ? 1 : .85,
                                        )
                                      : theme.colorScheme.onSurface.withValues(
                                          alpha: open ? 1 : .5,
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
            ),
          ),
        ),
      ),
    );
  }
}
