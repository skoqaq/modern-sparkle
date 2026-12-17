part of 'main.dart';

typedef CfwMenuEntry = (String, IconData, String);

List<CfwMenuEntry> subscriptionMenu({
  required bool remote,
  required bool home,
  required bool chinese,
}) {
  String label(String en, String zh) => chinese ? zh : en;
  return [
    if (home) ('home', Icons.home, label('Open web page', '打开主页')),
    ('edit', Icons.edit, label('Edit', '编辑')),
    ('external', Icons.edit, label('Edit externally', '外部编辑器打开')),
    if (remote) ('refresh', Icons.refresh, label('Update', '更新')),
    ('reveal', Icons.folder, label('Show in folder', '在文件夹中显示')),
    if (remote) ('diff', Icons.merge_type, label('Diff', '差异对比')),
    ('proxies', Icons.send, label('Proxies', '代理')),
    ('rules', Icons.rule, label('Rules', '规则')),
    ('copy', Icons.content_copy, label('Copy', '复制')),
    if (remote) ...[
      ('qr', Icons.qr_code, label('QRCode', '二维码')),
      ('parsers', Icons.account_tree, label('Parsers', '预处理器')),
    ],
    ('action', Icons.code, label('Run script', '运行脚本')),
    ('settings', Icons.settings, label('Settings', '设置')),
    ('delete', Icons.delete, label('Delete', '删除')),
  ];
}

Future<String?> cfwMenu(
  BuildContext context,
  Offset position,
  List<CfwMenuEntry> entries, {
  required bool chinese,
}) => showGeneralDialog<String>(
  context: context,
  barrierDismissible: true,
  barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
  barrierColor: Colors.transparent,
  transitionDuration: Duration.zero,
  pageBuilder: (context, _, _) =>
      _CfwMenu(position: position, entries: entries, chinese: chinese),
);

class _CfwMenu extends StatefulWidget {
  const _CfwMenu({
    required this.position,
    required this.entries,
    required this.chinese,
  });
  final Offset position;
  final List<CfwMenuEntry> entries;
  final bool chinese;
  @override
  State<_CfwMenu> createState() => _CfwMenuState();
}

class _CfwMenuState extends State<_CfwMenu> {
  final scroll = ScrollController();
  late final nodes = List.generate(
    widget.entries.length,
    (i) => FocusNode(debugLabel: widget.entries[i].$1),
  );
  int focused = -1;
  bool atEnd = false;

  @override
  void initState() {
    super.initState();
    scroll.addListener(trackEnd);
  }

  void trackEnd() {
    final end = scroll.position.extentAfter < 1;
    if (end != atEnd) setState(() => atEnd = end);
  }

  @override
  void dispose() {
    scroll.dispose();
    for (final node in nodes) {
      node.dispose();
    }
    super.dispose();
  }

  void move(int i) {
    final node = nodes[i % nodes.length];
    node.requestFocus();
    if (node.context != null) {
      Scrollable.ensureVisible(node.context!, alignment: .5);
    }
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, bounds) {
      const itemHeight = 32.0;
      const width = 160.0;
      final naturalHeight = 12 + widget.entries.length * itemHeight;
      final y = widget.position.dy.clamp(26.0, bounds.maxHeight - 10);
      final below = bounds.maxHeight - 10 - y, above = y - 26.0;
      final down =
          below >= naturalHeight || (above < naturalHeight && below >= above);
      final available = down ? below : above;
      final height = naturalHeight.clamp(0.0, available);
      final x =
          (widget.position.dx + width <= bounds.maxWidth
                  ? widget.position.dx
                  : widget.position.dx - width)
              .clamp(0.0, bounds.maxWidth - width);
      final clipped = naturalHeight - height > 1;
      return Stack(
        children: [
          Positioned.fill(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => Navigator.pop(context),
              onSecondaryTap: () => Navigator.pop(context),
            ),
          ),
          Positioned(
            left: x,
            top: down ? y : y - height,
            width: width,
            height: height,
            child: Material(
              color: const Color(0xff4e4e4e),
              elevation: 6,
              shadowColor: Colors.black54,
              borderRadius: BorderRadius.circular(5),
              clipBehavior: Clip.antiAlias,
              child: Focus(
                autofocus: true,
                onKeyEvent: (_, e) {
                  if (e is KeyUpEvent || nodes.isEmpty) {
                    return KeyEventResult.ignored;
                  }
                  if (e.logicalKey == LogicalKeyboardKey.escape) {
                    Navigator.pop(context);
                    return KeyEventResult.handled;
                  }
                  final index = switch (e.logicalKey) {
                    LogicalKeyboardKey.arrowDown => focused + 1,
                    LogicalKeyboardKey.arrowUp =>
                      focused <= 0 ? nodes.length - 1 : focused - 1,
                    LogicalKeyboardKey.home => 0,
                    LogicalKeyboardKey.end => nodes.length - 1,
                    _ => null,
                  };
                  if (index == null) return KeyEventResult.ignored;
                  move(index);
                  return KeyEventResult.handled;
                },
                child: Stack(
                  children: [
                    ListView(
                      controller: scroll,
                      padding: const EdgeInsets.symmetric(
                        vertical: 6,
                        horizontal: 5,
                      ),
                      children: [
                        for (final (i, entry) in widget.entries.indexed)
                          SizedBox(
                            height: itemHeight,
                            child: Padding(
                              padding: const EdgeInsets.symmetric(vertical: 1),
                              child: InkWell(
                                focusNode: nodes[i],
                                onFocusChange: (v) {
                                  if (v) focused = i;
                                },
                                onTap: () => Navigator.pop(context, entry.$1),
                                borderRadius: BorderRadius.circular(3),
                                hoverColor: const Color(0xff302a2a),
                                focusColor: const Color(0xff302a2a),
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 10,
                                  ),
                                  child: Row(
                                    children: [
                                      Icon(
                                        entry.$2,
                                        size: 14,
                                        color: Colors.white,
                                      ),
                                      const SizedBox(width: 15),
                                      Expanded(
                                        child: Text(
                                          entry.$3,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(
                                            fontSize: 13,
                                            color: Colors.white,
                                            fontWeight: FontWeight.w400,
                                            letterSpacing: 0,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                    if (clipped && !atEnd)
                      Positioned(
                        left: 0,
                        right: 0,
                        bottom: 0,
                        child: Material(
                          color: const Color(0xff6f6f6f),
                          child: InkWell(
                            onTap: () => scroll.animateTo(
                              (scroll.offset + height * .7).clamp(
                                0.0,
                                scroll.position.maxScrollExtent,
                              ),
                              duration: const Duration(milliseconds: 120),
                              curve: Curves.easeOut,
                            ),
                            child: SizedBox(
                              height: 30,
                              child: Row(
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  Text(
                                    widget.chinese
                                        ? '向下滚动查看更多'
                                        : 'scroll to view more',
                                    style: const TextStyle(
                                      fontSize: 12,
                                      color: Colors.white,
                                    ),
                                  ),
                                  const Icon(
                                    Icons.arrow_drop_down,
                                    color: Colors.white,
                                    size: 16,
                                  ),
                                ],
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
        ],
      );
    },
  );
}
