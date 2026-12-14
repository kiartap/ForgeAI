import 'dart:async';
import 'dart:io';

/// Simple leveled logger (5: record task execution, permission requests and
/// key operations for troubleshooting).
class Logger {
  final List<LogEntry> entries = [];
  final StreamController<LogEntry> _ctrl = StreamController<LogEntry>.broadcast();

  Stream<LogEntry> get onEntry => _ctrl.stream;

  void log(LogLevel level, String source, String message) {
    final entry = LogEntry(DateTime.now(), level, source, message);
    entries.add(entry);
    if (!_ctrl.isClosed) _ctrl.add(entry);
  }

  void info(String source, String message) => log(LogLevel.info, source, message);
  void warn(String source, String message) => log(LogLevel.warn, source, message);
  void error(String source, String message) => log(LogLevel.error, source, message);

  Future<void> dispose() => _ctrl.close();
}

enum LogLevel { info, warn, error }

class LogEntry {
  final DateTime time;
  final LogLevel level;
  final String source;
  final String message;
  LogEntry(this.time, this.level, this.source, this.message);

  @override
  String toString() => '[${time.toIso8601String()}] ${level.name.toUpperCase()} $source: $message';
}