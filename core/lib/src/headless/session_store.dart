import 'dart:convert';
import 'dart:io';

/// 无头网页端的会话持久化存储。
///
/// 把会话消息与最近一次任务快照写入 `dataDir/sessions.json`，
/// 服务重启或浏览器刷新后仍能恢复对话与计划。
class SessionStore {
  final String? dataDir;
  final List<Map<String, dynamic>> _sessions = <Map<String, dynamic>>[];
  final int maxSessions;
  static const int _defaultMaxSessions = 80;

  SessionStore._internal(this.dataDir, this.maxSessions);

  factory SessionStore(
      {String? dataDir, int maxSessions = _defaultMaxSessions}) {
    final SessionStore store = SessionStore._internal(dataDir, maxSessions);
    store.load();
    return store;
  }

  File? get _file {
    final String? dir = dataDir;
    if (dir == null || dir.trim().isEmpty) return null;
    return File('$dir${Platform.pathSeparator}sessions.json');
  }

  void load() {
    _sessions.clear();
    final File? f = _file;
    if (f == null || !f.existsSync()) return;
    try {
      final Object? decoded = jsonDecode(f.readAsStringSync());
      if (decoded is! Map) return;
      final Object? list = decoded['sessions'];
      if (list is! List) return;
      for (final Object? raw in list) {
        if (raw is! Map) continue;
        final Map<String, dynamic> m = Map<String, dynamic>.from(raw);
        final String id = (m['id'] ?? '').toString().trim();
        if (id.isEmpty) continue;
        final List<Map<String, dynamic>> messages = <Map<String, dynamic>>[];
        final Object? rawMessages = m['messages'];
        if (rawMessages is List) {
          for (final Object? mr in rawMessages) {
            if (mr is Map) messages.add(Map<String, dynamic>.from(mr));
          }
        }
        final Map<String, dynamic> session = <String, dynamic>{
          'id': id,
          'title': (m['title'] ?? '新会话').toString(),
          'created_at':
              (m['created_at'] ?? DateTime.now().toIso8601String()).toString(),
          'updated_at':
              (m['updated_at'] ?? DateTime.now().toIso8601String()).toString(),
          'messages': messages,
        };
        if (m['job'] is Map) {
          session['job'] = Map<String, dynamic>.from(m['job'] as Map);
        }
        if (m['job_id'] != null) session['job_id'] = m['job_id'].toString();
        _sessions.add(session);
      }
      _sort();
    } catch (_) {
      // 损坏的会话文件不阻塞服务启动。
      _sessions.clear();
    }
  }

  void save() {
    final File? f = _file;
    if (f == null) return;
    try {
      if (!f.parent.existsSync()) f.parent.createSync(recursive: true);
      final File tmp = File('${f.path}.tmp');
      tmp.writeAsStringSync(jsonEncode(<String, dynamic>{
        'version': 1,
        'sessions': _sessions,
      }));
      tmp.renameSync(f.path);
    } catch (_) {
      // 写盘失败不影响当前会话继续使用。
    }
  }

  void _sort() {
    _sessions.sort((Map<String, dynamic> a, Map<String, dynamic> b) {
      final String ta = (a['updated_at'] ?? '').toString();
      final String tb = (b['updated_at'] ?? '').toString();
      return tb.compareTo(ta);
    });
  }

  List<Map<String, dynamic>> summaries() {
    _sort();
    return _sessions
        .map((Map<String, dynamic> s) => <String, dynamic>{
              'id': s['id'],
              'title': s['title'],
              'created_at': s['created_at'],
              'updated_at': s['updated_at'],
              'message_count':
                  s['messages'] is List ? (s['messages'] as List).length : 0,
              'job_id': s['job_id'],
            })
        .toList(growable: false);
  }

  List<Map<String, dynamic>> get all => _sessions;

  Map<String, dynamic>? get(String id) {
    for (final Map<String, dynamic> s in _sessions) {
      if (s['id'] == id) return s;
    }
    return null;
  }

  String _newId() => 'sess-${DateTime.now().microsecondsSinceEpoch}';

  Map<String, dynamic> create({
    String? id,
    String title = '新会话',
  }) {
    final DateTime now = DateTime.now();
    final Map<String, dynamic> session = <String, dynamic>{
      'id': (id != null && id.trim().isNotEmpty) ? id.trim() : _newId(),
      'title': title.trim().isEmpty ? '新会话' : title.trim(),
      'created_at': now.toIso8601String(),
      'updated_at': now.toIso8601String(),
      'messages': <Map<String, dynamic>>[],
    };
    _sessions.insert(0, session);
    while (_sessions.length > maxSessions) {
      _sessions.removeLast();
    }
    save();
    return session;
  }

  /// 获取已有会话；不存在则创建（保留调用方传入的 id 以便前端绑定）。
  Map<String, dynamic> ensure(String? id, {String? title}) {
    final String? trimmed = id?.trim();
    if (trimmed != null && trimmed.isNotEmpty) {
      final Map<String, dynamic>? existing = get(trimmed);
      if (existing != null) return existing;
      return create(id: trimmed, title: title ?? '新会话');
    }
    return create(title: title ?? '新会话');
  }

  bool delete(String id) {
    final int before = _sessions.length;
    _sessions.removeWhere((Map<String, dynamic> s) => s['id'] == id);
    if (_sessions.length != before) {
      save();
      return true;
    }
    return false;
  }

  void _touch(Map<String, dynamic> session) {
    session['updated_at'] = DateTime.now().toIso8601String();
    _sort();
    save();
  }

  void appendMessage(
    String sessionId, {
    required String role,
    required String content,
    Map<String, dynamic>? extra,
  }) {
    final Map<String, dynamic>? session = get(sessionId);
    if (session == null) return;
    final List<Map<String, dynamic>> messages =
        (session['messages'] as List).cast<Map<String, dynamic>>();
    final Map<String, dynamic> msg = <String, dynamic>{
      'id': 'msg-${DateTime.now().microsecondsSinceEpoch}-${messages.length}',
      'role': role,
      'content': content,
      'at': DateTime.now().toIso8601String(),
      ...?extra,
    };
    messages.add(msg);
    if (role == 'user' &&
        (session['title'] == '新会话' || session['title'] == null)) {
      final String clean = content.replaceAll(RegExp(r'\s+'), ' ').trim();
      if (clean.isNotEmpty) {
        session['title'] =
            clean.length > 36 ? '${clean.substring(0, 36)}…' : clean;
      }
    }
    _touch(session);
  }

  void setJob(String sessionId, String jobId,
      {Map<String, dynamic>? snapshot}) {
    final Map<String, dynamic>? session = get(sessionId);
    if (session == null) return;
    session['job_id'] = jobId;
    if (snapshot != null) session['job'] = snapshot;
    _touch(session);
  }
}
