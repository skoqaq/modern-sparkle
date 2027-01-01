import 'dart:async';

/// Distinguishes tray single-click (toggle) from double-click (always show).
/// CFW 0.20.21 had no double-click listener; this overlay is user-required.
class TrayClickGate {
  TrayClickGate({this.doubleClick = const Duration(milliseconds: 280)});

  final Duration doubleClick;
  Timer? _pending;

  void onMouseDown({
    required void Function() onSingle,
    required void Function() onDouble,
  }) {
    if (_pending != null) {
      _pending!.cancel();
      _pending = null;
      onDouble();
      return;
    }
    _pending = Timer(doubleClick, () {
      _pending = null;
      onSingle();
    });
  }

  void dispose() {
    _pending?.cancel();
    _pending = null;
  }
}
