/// 结构化执行日志。
///
/// 硬性要求：绝不记录 API Key、Cookie、Token 等凭证。
/// 提供脱敏函数，任何进入日志的文本都经过过滤。

enum LogLevel { debug, info, warn, error }

class LogEntry {
  final DateTime time;
  final LogLevel level;
  final String scope;
  final String message;

  const LogEntry(this.level, this.scope, this.message, this.time);

  Map<String, dynamic> toJson() => <String, dynamic>{
        'time': time.toIso8601String(),
        'level': level.name,
        'scope': scope,
        'message': message,
      };

  @override
  String toString() =>
      '[${time.toIso8601String()}] ${level.name.toUpperCase()} $scope: $message';
}

/// 日志器。写入前统一经过 [redact] 脱敏。
class Logger {
  final List<LogEntry> _entries = <LogEntry>[];
  final void Function(LogEntry)? sink;

  Logger({this.sink});

  List<LogEntry> get entries => List<LogEntry>.unmodifiable(_entries);

  void debug(String scope, String message) =>
      _log(LogLevel.debug, scope, message);
  void info(String scope, String message) =>
      _log(LogLevel.info, scope, message);
  void warn(String scope, String message) =>
      _log(LogLevel.warn, scope, message);
  void error(String scope, String message) =>
      _log(LogLevel.error, scope, message);

  void _log(LogLevel level, String scope, String message) {
    final String safe = redact(message);
    final LogEntry entry = LogEntry(level, scope, safe, DateTime.now());
    _entries.add(entry);
    sink?.call(entry);
  }

  /// 脱敏：移除常见的凭证痕迹（key/token/secret/authorization/cookie）。
  static String redact(String input) {
    String out = input;
    // 先处理 Bearer <value>，避免被通用 kv 规则只吞掉 "Bearer" 留下值。
    final RegExp bearer =
        RegExp(r'bearer\s+[A-Za-z0-9._-]+', caseSensitive: false);
    out = out.replaceAll(bearer, 'Bearer ***REDACTED***');
    final RegExp kv = RegExp(
      r'(api[_-]?key|access[_-]?token|token|secret|authorization|cookie|password)\s*[:=]\s*(\S+)',
      caseSensitive: false,
    );
    out = out.replaceAllMapped(kv, (Match m) => '${m.group(1)}=***REDACTED***');
    return out;
  }

  void clear() => _entries.clear();
}
