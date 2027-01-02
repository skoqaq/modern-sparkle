// Isolates the window_manager / tray_manager 0.5.x legacy compat adapter until
// cross-platform migration to the native API completes.
// ignore_for_file: deprecated_member_use

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:desktop_drop/desktop_drop.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/services.dart';
import 'package:hotkey_manager/hotkey_manager.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tray_manager/legacy.dart';
import 'package:window_manager/legacy.dart';

import 'tray_clicks.dart';

class PlatformWindowCallbacks {
  const PlatformWindowCallbacks({
    this.onShowWindow,
    this.onToggleWindow,
    this.onCloseWindow,
    this.onMinimizeWindow,
    this.onFocusChanged,
    this.onTrayRightClick,
    this.onTrayMenuClick,
  });

  final VoidCallback? onShowWindow;
  final VoidCallback? onToggleWindow;
  final VoidCallback? onCloseWindow;
  final VoidCallback? onMinimizeWindow;
  final ValueChanged<bool>? onFocusChanged;
  final VoidCallback? onTrayRightClick;
  final ValueChanged<String>? onTrayMenuClick;
}

class TrayMenuEntry {
  const TrayMenuEntry({
    this.key,
    this.label = '',
    this.isSeparator = false,
    this.checked,
    this.submenu,
  });

  final String? key;
  final String label;
  final bool isSeparator;
  final bool? checked;
  final List<TrayMenuEntry>? submenu;
}

abstract class PlatformShell {
  bool get isDesktop;

  Future<void> initializeWindow({
    required bool startInTray,
    required bool dark,
    required Color backgroundColor,
  });

  void attachCallbacks(PlatformWindowCallbacks callbacks);
  void detachCallbacks();

  Future<void> setBackgroundColor(Color color);
  Future<void> showWindow();
  Future<void> hideWindow();
  Future<void> minimizeWindow();
  Future<bool> toggleMaximize();
  Future<void> setAlwaysOnTop(bool pinned);
  Future<void> startDragging();
  Future<void> destroyWindow();

  Future<void> setTrayIcon(String iconPath, {String? tooltip});
  Future<void> setTrayMenu(List<TrayMenuEntry> entries);
  Future<void> popUpTrayMenu();
  Future<void> destroyTray();
  Future<String?> writeGeneratedTrayIcon({
    required String homeDir,
    required List<String> parts,
    required String speedText,
    required String modeChar,
    required String customText,
    required bool transparent,
    required Color foreground,
    required Color accent,
    bool hasError = false,
    bool tunActive = false,
  });

  Future<void> unregisterAllHotkeys();
  Future<void> registerHotkey(String encodedJson, VoidCallback onPressed);
  Widget buildHotkeyRecorder({
    required String? initialEncodedJson,
    required ValueChanged<String?> onRecorded,
  });
  String? formatHotkeyLabel(String? encodedJson);

  Future<String?> pickYamlFile();
  Future<String?> pickAnyFile();
  Future<String?> pickDirectory();
  Future<String?> saveTextFile({
    required String suggestedName,
    required String content,
  });

  Widget wrapDropTarget({
    required ValueChanged<List<String>> onFilesDropped,
    required Widget child,
  });

  Future<List<String>> listNetworkInterfaceNames();
}

PlatformShell createDefaultPlatformShell() {
  if (Platform.isWindows || Platform.isLinux) {
    return DesktopPlatformShell();
  }
  return NoopPlatformShell();
}

class NoopPlatformShell implements PlatformShell {
  NoopPlatformShell({this.desktopSemantics = false});

  /// When true the shell reports [isDesktop] == true while every window,
  /// tray and hotkey call stays a no-op. Used by widget tests so desktop-only
  /// behaviour (pin/maximize/close, tray setup) is exercised without plugins.
  final bool desktopSemantics;

  @override
  bool get isDesktop => desktopSemantics;

  @override
  void attachCallbacks(PlatformWindowCallbacks callbacks) {}

  @override
  void detachCallbacks() {}

  @override
  Future<void> initializeWindow({
    required bool startInTray,
    required bool dark,
    required Color backgroundColor,
  }) async {}

  @override
  Future<void> setBackgroundColor(Color color) async {}

  @override
  Future<void> showWindow() async {}

  @override
  Future<void> hideWindow() async {}

  @override
  Future<void> minimizeWindow() async {}

  @override
  Future<bool> toggleMaximize() async => false;

  @override
  Future<void> setAlwaysOnTop(bool pinned) async {}

  @override
  Future<void> startDragging() async {}

  @override
  Future<void> destroyWindow() async {}

  @override
  Future<void> setTrayIcon(String iconPath, {String? tooltip}) async {}

  @override
  Future<void> setTrayMenu(List<TrayMenuEntry> entries) async {}

  @override
  Future<void> popUpTrayMenu() async {}

  @override
  Future<void> destroyTray() async {}

  @override
  Future<String?> writeGeneratedTrayIcon({
    required String homeDir,
    required List<String> parts,
    required String speedText,
    required String modeChar,
    required String customText,
    required bool transparent,
    required Color foreground,
    required Color accent,
    bool hasError = false,
    bool tunActive = false,
  }) async => null;

  @override
  Future<void> unregisterAllHotkeys() async {}

  @override
  Future<void> registerHotkey(
    String encodedJson,
    VoidCallback onPressed,
  ) async {}

  @override
  Widget buildHotkeyRecorder({
    required String? initialEncodedJson,
    required ValueChanged<String?> onRecorded,
  }) => const SizedBox.shrink();

  @override
  String? formatHotkeyLabel(String? encodedJson) => null;

  @override
  Future<String?> pickYamlFile() async {
    // Android: SAF document picker through file_selector_android (the
    // picked document is copied into the app cache, so the returned path
    // is directly readable for profile import).
    if (!Platform.isAndroid) return null;
    const typeGroup = XTypeGroup(label: 'YAML', extensions: ['yaml', 'yml']);
    final file = await openFile(acceptedTypeGroups: [typeGroup]);
    return file?.path;
  }

  @override
  Future<String?> pickAnyFile() async {
    if (!Platform.isAndroid) return null;
    final file = await openFile();
    return file?.path;
  }

  @override
  Future<String?> pickDirectory() async => null;

  @override
  Future<String?> saveTextFile({
    required String suggestedName,
    required String content,
  }) async => null;

  @override
  Widget wrapDropTarget({
    required ValueChanged<List<String>> onFilesDropped,
    required Widget child,
  }) => child;

  @override
  Future<List<String>> listNetworkInterfaceNames() async {
    try {
      return (await NetworkInterface.list()).map((e) => e.name).toList();
    } catch (_) {
      return const [];
    }
  }
}

class DesktopPlatformShell
    with WindowListener, TrayListener
    implements PlatformShell {
  PlatformWindowCallbacks _callbacks = const PlatformWindowCallbacks();
  bool _listenersAttached = false;
  final _trayClicks = TrayClickGate();

  @override
  bool get isDesktop => true;

  @override
  Future<void> initializeWindow({
    required bool startInTray,
    required bool dark,
    required Color backgroundColor,
  }) async {
    await windowManager.ensureInitialized();
    await windowManager.setBackgroundColor(backgroundColor);
    await windowManager.setPreventClose(true);
    await windowManager.waitUntilReadyToShow(
      const WindowOptions(
        size: Size(850, 610),
        minimumSize: Size(850, 603),
        center: true,
        title: 'ModernSparkle',
        titleBarStyle: TitleBarStyle.hidden,
      ),
      () async {
        if (startInTray) return;
        await windowManager.show();
        await windowManager.focus();
      },
    );
  }

  @override
  void attachCallbacks(PlatformWindowCallbacks callbacks) {
    _callbacks = callbacks;
    if (!_listenersAttached) {
      windowManager.addListener(this);
      trayManager.addListener(this);
      _listenersAttached = true;
    }
  }

  @override
  void detachCallbacks() {
    if (_listenersAttached) {
      windowManager.removeListener(this);
      trayManager.removeListener(this);
      _listenersAttached = false;
    }
    _callbacks = const PlatformWindowCallbacks();
  }

  @override
  void onWindowClose() => _callbacks.onCloseWindow?.call();

  @override
  void onWindowMinimize() => _callbacks.onMinimizeWindow?.call();

  @override
  void onWindowRestore() => _callbacks.onShowWindow?.call();

  @override
  void onWindowFocus() => _callbacks.onFocusChanged?.call(true);

  @override
  void onWindowBlur() => _callbacks.onFocusChanged?.call(false);

  @override
  void onTrayIconMouseDown() {
    _trayClicks.onMouseDown(
      onSingle: () =>
          (_callbacks.onToggleWindow ?? _callbacks.onShowWindow)?.call(),
      onDouble: () => _callbacks.onShowWindow?.call(),
    );
  }

  @override
  void onTrayIconRightMouseDown() => _callbacks.onTrayRightClick?.call();

  @override
  void onTrayMenuItemClick(MenuItem menuItem) {
    final key = menuItem.key;
    if (key != null) {
      _callbacks.onTrayMenuClick?.call(key);
    }
  }

  @override
  Future<void> setBackgroundColor(Color color) async {
    try {
      await windowManager.setBackgroundColor(color);
    } catch (_) {}
  }

  @override
  Future<void> showWindow() async {
    await windowManager.show();
    await windowManager.focus();
  }

  @override
  Future<void> hideWindow() => windowManager.hide();

  @override
  Future<void> minimizeWindow() => windowManager.minimize();

  @override
  Future<bool> toggleMaximize() async {
    final isMax = await windowManager.isMaximized();
    if (isMax) {
      await windowManager.unmaximize();
    } else {
      await windowManager.maximize();
    }
    return !isMax;
  }

  @override
  Future<void> setAlwaysOnTop(bool pinned) =>
      windowManager.setAlwaysOnTop(pinned);

  @override
  Future<void> startDragging() => windowManager.startDragging();

  @override
  Future<void> destroyWindow() => windowManager.destroy();

  @override
  Future<void> setTrayIcon(String iconPath, {String? tooltip}) async {
    await trayManager.setIcon(iconPath);
    if (tooltip != null) {
      await trayManager.setToolTip(tooltip);
    }
  }

  MenuItem _toMenuItem(TrayMenuEntry entry) {
    if (entry.isSeparator) return MenuItem.separator();
    if (entry.submenu != null) {
      return MenuItem.submenu(
        label: entry.label,
        submenu: Menu(items: entry.submenu!.map(_toMenuItem).toList()),
      );
    }
    if (entry.checked != null) {
      return MenuItem.checkbox(
        key: entry.key,
        checked: entry.checked!,
        label: entry.label,
      );
    }
    return MenuItem(key: entry.key, label: entry.label);
  }

  @override
  Future<void> setTrayMenu(List<TrayMenuEntry> entries) => trayManager
      .setContextMenu(Menu(items: entries.map(_toMenuItem).toList()));

  @override
  Future<void> popUpTrayMenu() => trayManager.popUpContextMenu();

  @override
  Future<void> destroyTray() => trayManager.destroy();

  @override
  Future<String?> writeGeneratedTrayIcon({
    required String homeDir,
    required List<String> parts,
    required String speedText,
    required String modeChar,
    required String customText,
    required bool transparent,
    required Color foreground,
    required Color accent,
    bool hasError = false,
    bool tunActive = false,
  }) async {
    if (homeDir.isEmpty) return null;
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    final effectiveParts = parts.isEmpty ? const ['icon'] : parts;
    final iconOnly =
        effectiveParts.length == 1 && effectiveParts.first == 'icon';
    if (!transparent && !iconOnly) {
      canvas.drawColor(const Color(0xFFF0F0F0), BlendMode.src);
    }

    final painters = <String, TextPainter>{};
    for (final id in effectiveParts.where((p) => p != 'icon')) {
      final text = switch (id) {
        'speed' => speedText,
        'mode' => modeChar,
        _ => customText,
      };
      painters[id] = TextPainter(
        text: TextSpan(
          text: text,
          style: TextStyle(fontSize: 28, color: foreground),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
    }

    if (iconOnly) {
      final fill = Paint()..color = accent;
      final stroke = Paint()
        ..color = Colors.white
        ..style = PaintingStyle.stroke
        ..strokeWidth = 6.2
        ..strokeJoin = StrokeJoin.round
        ..strokeCap = StrokeCap.round;
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          const Rect.fromLTWH(2, 2, 60, 60),
          const Radius.circular(13.2),
        ),
        fill,
      );
      final path = Path()
        ..moveTo(32, 15.2)
        ..lineTo(17.6, 33.2)
        ..lineTo(32, 48.8)
        ..lineTo(46.4, 33.2)
        ..close();
      canvas.drawPath(path, stroke);
    } else {
      final width =
          effectiveParts.fold<double>(
            0,
            (sum, id) => sum + (id == 'icon' ? 40 : painters[id]!.width),
          ) +
          4 * (effectiveParts.length - 1);
      final scale = (58 / (width <= 0 ? 40 : width)).clamp(0.01, 1.0);
      canvas.translate((64 - width * scale) / 2, 32);
      canvas.scale(scale);

      for (final id in effectiveParts) {
        if (id == 'icon') {
          final fill = Paint()..color = accent;
          final stroke = Paint()
            ..color = Colors.white
            ..style = PaintingStyle.stroke
            ..strokeWidth = 3.8
            ..strokeJoin = StrokeJoin.round
            ..strokeCap = StrokeCap.round;
          canvas.drawRRect(
            RRect.fromRectAndRadius(
              const Rect.fromLTWH(2, -18, 36, 36),
              const Radius.circular(8),
            ),
            fill,
          );
          final path = Path()
            ..moveTo(20, -10.1)
            ..lineTo(11.4, 0.7)
            ..lineTo(20, 10.1)
            ..lineTo(28.6, 0.7)
            ..close();
          canvas.drawPath(path, stroke);
          canvas.translate(44, 0);
        } else {
          final p = painters[id]!;
          p.paint(canvas, Offset(0, -p.height / 2));
          canvas.translate(p.width + 4, 0);
        }
      }
    }

    for (final p in painters.values) {
      p.dispose();
    }

    // Status corner badge so error / TUN / mode state is readable without hovering.
    if (hasError || iconOnly) {
      final badgeText = hasError
          ? '!'
          : tunActive
          ? 'T'
          : (modeChar.isEmpty ? '' : modeChar.substring(0, 1).toUpperCase());
      if (badgeText.isNotEmpty) {
        final badgeColor = hasError
            ? const Color(0xFFD33928)
            : tunActive
            ? const Color(0xFF16A34A)
            : const Color(0xFF1F2937);
        const center = Offset(49, 49);
        canvas.drawCircle(center, 14, Paint()..color = Colors.white);
        canvas.drawCircle(center, 11.5, Paint()..color = badgeColor);
        final bp = TextPainter(
          text: TextSpan(
            text: badgeText,
            style: const TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w800,
              color: Colors.white,
              height: 1.0,
            ),
          ),
          textDirection: TextDirection.ltr,
        )..layout();
        bp.paint(
          canvas,
          Offset(center.dx - bp.width / 2, center.dy - bp.height / 2),
        );
        bp.dispose();
      }
    }

    final picture = recorder.endRecording();
    final image = await picture.toImage(64, 64);
    final png = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    picture.dispose();
    if (png == null) return null;

    final dir = Directory(homeDir);
    if (!dir.existsSync()) dir.createSync(recursive: true);

    if (Platform.isWindows) {
      final header = ByteData(22)
        ..setUint16(2, 1, Endian.little)
        ..setUint16(4, 1, Endian.little)
        ..setUint8(6, 64)
        ..setUint8(7, 64)
        ..setUint16(10, 1, Endian.little)
        ..setUint16(12, 32, Endian.little)
        ..setUint32(14, png.lengthInBytes, Endian.little)
        ..setUint32(18, 22, Endian.little);
      final out = File('$homeDir${Platform.pathSeparator}tray-status.ico');
      await out.writeAsBytes([
        ...header.buffer.asUint8List(),
        ...png.buffer.asUint8List(png.offsetInBytes, png.lengthInBytes),
      ]);
      return out.path;
    }

    final out = File('$homeDir${Platform.pathSeparator}tray-status.png');
    await out.writeAsBytes(
      png.buffer.asUint8List(png.offsetInBytes, png.lengthInBytes),
    );
    return out.path;
  }

  @override
  Future<void> unregisterAllHotkeys() => hotKeyManager.unregisterAll();

  @override
  Future<void> registerHotkey(
    String encodedJson,
    VoidCallback onPressed,
  ) async {
    final hotKey = _decodeHotKeyJson(encodedJson);
    if (hotKey == null) return;
    await hotKeyManager.register(hotKey, keyDownHandler: (_) => onPressed());
  }

  HotKey? _decodeHotKeyJson(String? encodedJson) {
    if (encodedJson == null || encodedJson.isEmpty) return null;
    try {
      final raw = _tryJsonDecode(encodedJson);
      if (raw is Map<String, dynamic>) {
        return HotKey.fromJson(raw);
      }
    } catch (_) {}
    return null;
  }

  dynamic _tryJsonDecode(String s) {
    try {
      return const _JsonHelper().decode(s);
    } catch (_) {
      return null;
    }
  }

  @override
  Widget buildHotkeyRecorder({
    required String? initialEncodedJson,
    required ValueChanged<String?> onRecorded,
  }) {
    final initial = _decodeHotKeyJson(initialEncodedJson);
    return HotKeyRecorder(
      initalHotKey: initial,
      onHotKeyRecorded: (hot) {
        if (HotKeyModifier.values.any(
          (m) => m.physicalKeys.contains(hot.physicalKey),
        )) {
          return;
        }
        onRecorded(const _JsonHelper().encode(hot.toJson()));
      },
    );
  }

  @override
  String? formatHotkeyLabel(String? encodedJson) {
    final hk = _decodeHotKeyJson(encodedJson);
    return hk?.debugName.replaceAll(' Left', '').replaceAll(' Right', '');
  }

  @override
  Future<String?> pickYamlFile() async {
    final f = await openFile(
      acceptedTypeGroups: const [
        XTypeGroup(label: 'YAML', extensions: ['yaml', 'yml']),
      ],
    );
    return f?.path;
  }

  @override
  Future<String?> pickAnyFile() async {
    final f = await openFile();
    return f?.path;
  }

  @override
  Future<String?> pickDirectory() => getDirectoryPath();

  @override
  Future<String?> saveTextFile({
    required String suggestedName,
    required String content,
  }) async {
    final location = await getSaveLocation(
      suggestedName: suggestedName,
      acceptedTypeGroups: const [
        XTypeGroup(label: 'Text', extensions: ['txt']),
      ],
    );
    if (location == null) return null;
    await File(location.path).writeAsString(content);
    return location.path;
  }

  @override
  Widget wrapDropTarget({
    required ValueChanged<List<String>> onFilesDropped,
    required Widget child,
  }) => DropTarget(
    onDragDone: (details) {
      final paths = details.files.map((e) => e.path).toList();
      if (paths.isNotEmpty) onFilesDropped(paths);
    },
    child: child,
  );

  @override
  Future<List<String>> listNetworkInterfaceNames() async {
    try {
      return (await NetworkInterface.list()).map((e) => e.name).toList();
    } catch (_) {
      return const [];
    }
  }
}

class _JsonHelper {
  const _JsonHelper();

  dynamic decode(String s) {
    // Avoid importing dart:convert in platform_shell header clutter? No, let's use simple JSON codec from services or convert.
    return _jsonCodec.decode(s);
  }

  String encode(Object? v) => _jsonCodec.encode(v);
}

const _jsonCodec = JsonCodec();
