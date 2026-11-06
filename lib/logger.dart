final _frame = RegExp(r'packages?[:/]([^ :]+)[: ](\d+):(\d+)');

/// Whether this runs in a browser.
const _isWeb = bool.fromEnvironment('dart.library.js_interop');

/// The output for log lines. Plain Dart prints them. The app sends them to
/// Flutter with `logToFlutter` so that Android drops none.
void Function(String line, StackTrace? stackTrace) logOutput = _print;

void _print(String line, StackTrace? stackTrace) {
  // Plain Dart has no other way to show a line.
  // ignore: avoid_print
  print(stackTrace == null ? line : '$line\n$stackTrace');
}

String _callerFileLine() {
  for (final line in StackTrace.current.toString().split('\n')) {
    final m = _frame.firstMatch(line);
    if (m != null && !m[1]!.contains('logger.dart')) {
      return '${m[1]}:${m[2]}:${m[3]}';
    }
  }
  return '<unknown file>';
}

final class Logger {
  final List<String> tags;

  const Logger(this.tags);

  void d(String text, [StackTrace? stackTrace]) => _log('D', text, stackTrace);
  void e(String text, [StackTrace? stackTrace]) => _log('E', text, stackTrace);
  void i(String text, [StackTrace? stackTrace]) => _log('I', text, stackTrace);
  void v(String text, [StackTrace? stackTrace]) {
    if (_isWeb) _log('V', text, stackTrace);
  }

  void w(String text, [StackTrace? stackTrace]) => _log('W', text, stackTrace);

  /// Run [future] without waiting for it and log an error mentioning [what] if
  /// it fails.
  void unawaited(String what, Future<void> future) {
    future.catchError((Object e) => this.e('Failed to $what: $e'));
  }

  void _log(String level, String text, StackTrace? stackTrace) =>
      logOutput('${_callerFileLine()}: $level $tags $text', stackTrace);
}
