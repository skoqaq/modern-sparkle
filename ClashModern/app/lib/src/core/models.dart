import 'dart:io';

typedef Json = Map<String, dynamic>;

class CliOptions {
  const CliOptions({this.homeDir, this.legacyDir, this.coreBin});

  final String? homeDir;
  final String? legacyDir;
  final String? coreBin;

  factory CliOptions.parse(List<String> args) {
    String? home;
    String? legacy;
    String? core;
    for (var i = 0; i < args.length; i++) {
      final arg = args[i];
      if (arg == '--home' && i + 1 < args.length) {
        home = args[++i];
      } else if (arg.startsWith('--home=')) {
        home = arg.substring(7);
      } else if (arg == '--legacy' && i + 1 < args.length) {
        legacy = args[++i];
      } else if (arg.startsWith('--legacy=')) {
        legacy = arg.substring(9);
      } else if (arg == '--core' && i + 1 < args.length) {
        core = args[++i];
      } else if (arg.startsWith('--core=')) {
        core = arg.substring(7);
      }
    }
    final env = Platform.environment;
    home ??= _nonEmpty(env['CFW_MODERN_HOME']);
    legacy ??= _nonEmpty(env['CFW_LEGACY_HOME']);
    core ??= _nonEmpty(env['CFW_CORE']);
    return CliOptions(homeDir: home, legacyDir: legacy, coreBin: core);
  }

  static String? _nonEmpty(String? v) =>
      v != null && v.trim().isNotEmpty ? v.trim() : null;
}

String formatTraffic(num bytes) {
  const units = ['B', 'KB', 'MB', 'GB', 'TB'];
  var idx = 0;
  var value = bytes.toDouble();
  if (value.isNaN || value < 0) value = 0;
  while (value >= 1024 && idx < units.length - 1) {
    value /= 1024;
    idx++;
  }
  return '${idx == 0 ? value.toInt() : value.toStringAsFixed(1)} ${units[idx]}';
}

(String value, String unit) formatRateParts(num bytesPerSecond) {
  final parts = formatTraffic(bytesPerSecond).split(' ');
  return (parts.first, '${parts.last}/s');
}

String formatTimestamp(num epochSeconds) {
  final t = DateTime.fromMillisecondsSinceEpoch(epochSeconds.toInt() * 1000);
  String two(int n) => n.toString().padLeft(2, '0');
  return '${t.year}-${two(t.month)}-${two(t.day)} ${two(t.hour)}:${two(t.minute)}:${two(t.second)}';
}

String formatSessionClock(int totalSeconds, String pattern) {
  final d = Duration(seconds: totalSeconds < 0 ? 0 : totalSeconds);
  String two(int x) => x.toString().padLeft(2, '0');
  return pattern
      .replaceAll('hh', two(d.inHours))
      .replaceAll('mm', two(d.inMinutes.remainder(60)))
      .replaceAll('ss', two(d.inSeconds.remainder(60)));
}

class AppAlert {
  const AppAlert({
    required this.code,
    required this.summary,
    this.detail = '',
    this.dismissible = true,
    required this.timestamp,
  });

  /// One of: 'core', 'tun', 'port', 'subscription', 'boot'.
  final String code;
  final String summary;
  final String detail;
  final bool dismissible;
  final DateTime timestamp;
}
