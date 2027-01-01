bool isWindowsTunStartFailureLog(String line) {
  final lower = line.toLowerCase();
  if (lower.contains('start tun') &&
      (lower.contains('error') || lower.contains('failed'))) {
    return true;
  }
  if (lower.contains('wintun') &&
      (lower.contains('not found') ||
          lower.contains('cannot find') ||
          lower.contains('failed'))) {
    return true;
  }
  if (lower.contains('access is denied') &&
      (lower.contains('tun') || lower.contains('wintun'))) {
    return true;
  }
  return false;
}

bool isTunStartFailureLog(String line, {required bool windows}) {
  if (windows) {
    return isWindowsTunStartFailureLog(line);
  }
  final lower = line.toLowerCase();
  return lower.contains('start tun listening error') ||
      (lower.contains('configure tun interface') &&
          lower.contains('operation not permitted'));
}