/// Compile-time application version and Git build metadata.
///
/// Build scripts inject `--dart-define=CM_GIT_SHA=<7-char-sha>` (and
/// optionally `CM_APP_VERSION=<VERSION>`) at compile time. Without those
/// defines (for example in `flutter test`), [displayVersion] falls back
/// cleanly to `v2027.01.003`.
class BuildInfo {
  const BuildInfo._();

  static const String version = String.fromEnvironment(
    'CM_APP_VERSION',
    defaultValue: '2027.01.003',
  );
  static const String commit = String.fromEnvironment('CM_GIT_SHA');

  static String format(String sha) =>
      sha.isEmpty ? 'v$version' : 'v$version+$sha';

  static String get displayVersion => format(commit);
}
