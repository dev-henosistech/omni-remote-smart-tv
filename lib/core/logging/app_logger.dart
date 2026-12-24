import 'dart:collection';

import 'package:flutter/foundation.dart';

enum LogLevel { debug, info, warning, error }

class LogEntry {
  LogEntry({
    required this.timestamp,
    required this.level,
    required this.tag,
    required this.message,
    this.error,
  });

  final DateTime timestamp;
  final LogLevel level;
  final String tag;
  final String message;
  final Object? error;

  String format() {
    final hh = timestamp.hour.toString().padLeft(2, '0');
    final mm = timestamp.minute.toString().padLeft(2, '0');
    final ss = timestamp.second.toString().padLeft(2, '0');
    final ms = timestamp.millisecond.toString().padLeft(3, '0');
    final lvl = level.name.toUpperCase().padRight(7);
    final errPart = error != null ? ' | $error' : '';
    return '[$hh:$mm:$ss.$ms] $lvl [$tag] $message$errPart';
  }
}

/// In-memory ring-buffer structured logger with listener support for diagnostics UI.
class AppLogger extends ChangeNotifier {
  AppLogger({this.maxEntries = 300});

  final int maxEntries;
  final ListQueue<LogEntry> _entries = ListQueue<LogEntry>();
  bool verboseEnabled = true;

  List<LogEntry> get entries => List.unmodifiable(_entries);

  void debug(String tag, String message) {
    if (!verboseEnabled) return;
    _add(LogLevel.debug, tag, message);
  }

  void info(String tag, String message) => _add(LogLevel.info, tag, message);

  void warn(String tag, String message, [Object? error]) =>
      _add(LogLevel.warning, tag, message, error);

  void error(String tag, String message, [Object? error]) =>
      _add(LogLevel.error, tag, message, error);

  void _add(LogLevel level, String tag, String message, [Object? error]) {
    final entry = LogEntry(
      timestamp: DateTime.now(),
      level: level,
      tag: tag,
      message: message,
      error: error,
    );
    _entries.addLast(entry);
    while (_entries.length > maxEntries) {
      _entries.removeFirst();
    }
    if (kDebugMode) {
      debugPrint(entry.format());
    }
    notifyListeners();
  }

  void clear() {
    _entries.clear();
    notifyListeners();
  }
}
