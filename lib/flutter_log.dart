import 'package:btox/logger.dart';
import 'package:flutter/foundation.dart';

/// Send log lines to debugPrint. That function throttles output, and Android
/// then drops no lines.
void logToFlutter() {
  logOutput = (line, stackTrace) => stackTrace == null
      ? debugPrint(line)
      : debugPrintStack(stackTrace: stackTrace, label: line);
}
