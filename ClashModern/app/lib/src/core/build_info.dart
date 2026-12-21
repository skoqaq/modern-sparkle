/// Compile-time application version and Git build metadata.
///
/// Build scripts inject `--dart-define=CM_GIT_SHA=<7-char-sha>` at compile
/// time. Without that define (for example in `flutter test`), [displayVersion]
/// falls back cleanly to `v2026.12`.
class BuildInfo {
  const BuildInfo._();

  static const String version = '2026.12';
  static const String commit = String.fromEnvironment('CM_GIT_SHA');

  static String format(String sha) =>
      sha.isEmpty ? 'v$version' : 'v$version+$sha';

  static String get displayVersion => format(commit);
}
