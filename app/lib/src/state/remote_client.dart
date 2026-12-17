import 'dart:convert';
import 'dart:io';

/// 远端 ForgeAI 无头服务的 HTTP 客户端（只依赖 dart:io）。
/// 认证使用 `/api/login` 下发的 forgeai_session Cookie。
class RemoteClient {
  String baseUrl;
  String? _session;
  final HttpClient _http = HttpClient()
    ..connectionTimeout = const Duration(seconds: 10);
  HttpClient get http => _http;

  RemoteClient(this.baseUrl) {
    baseUrl = normalizeUrl(baseUrl);
  }

  static String normalizeUrl(String raw) {
    String u = raw.trim();
    if (u.isEmpty) return u;
    if (!u.startsWith('http://') && !u.startsWith('https://')) {
      u = 'http://$u';
    }
    while (u.endsWith('/')) {
      u = u.substring(0, u.length - 1);
    }
    if (!u.contains('://') || u == 'http://' || u == 'https://') return u;
    return u;
  }

  String? get session => _session;
  bool get hasSession => _session != null && _session!.isNotEmpty;

  Future<Map<String, dynamic>> request(
    String method,
    String path, {
    Map<String, dynamic>? body,
    Map<String, String>? query,
  }) async {
    final Uri base = Uri.parse(baseUrl);
    final Uri uri = base.replace(
      path: '${base.path}$path',
      queryParameters: (query == null || query.isEmpty) ? null : query,
    );
    final HttpClientRequest req = await _http.openUrl(method, uri);
    req.headers.set('Accept', 'application/json');
    if (_session != null) {
      req.headers.set('Cookie', 'forgeai_session=$_session');
    }
    if (body != null) {
      req.headers.contentType = ContentType.json;
      req.add(utf8.encode(jsonEncode(body)));
    }
    final HttpClientResponse resp = await req.close();
    final String text = await utf8.decoder.bind(resp).join();
    Map<String, dynamic> data = <String, dynamic>{};
    if (text.isNotEmpty) {
      try {
        final Object? decoded = jsonDecode(text);
        if (decoded is Map<String, dynamic>) data = decoded;
      } catch (_) {
        data = <String, dynamic>{'error': 'invalid_response', 'message': text};
      }
    }
    // 登录接口：抓取 session cookie。
    if (path == '/api/login' && resp.statusCode == 200) {
      final List<String> cookies = resp.cookies
          .where((Cookie c) => c.name == 'forgeai_session')
          .map((Cookie c) => c.value)
          .toList();
      final String? headerCookie = resp.headers.value('set-cookie');
      if (cookies.isNotEmpty) {
        _session = cookies.first;
      } else if (headerCookie != null) {
        final RegExpMatch? m =
            RegExp(r'forgeai_session=([^;]+)').firstMatch(headerCookie);
        if (m != null) _session = m.group(1);
      }
    }
    return <String, dynamic>{
      'status': resp.statusCode,
      'ok': resp.statusCode >= 200 && resp.statusCode < 300,
      ...data,
    };
  }

  Future<Map<String, dynamic>> getJson(String path,
          {Map<String, String>? query}) =>
      request('GET', path, query: query);

  Future<Map<String, dynamic>> postJson(String path,
          [Map<String, dynamic>? body]) =>
      request('POST', path, body: body ?? <String, dynamic>{});

  Future<void> login(String token) async {
    _session = null;
    final Map<String, dynamic> r =
        await postJson('/api/login', <String, dynamic>{'token': token});
    if (r['ok'] != true || !hasSession) {
      throw RemoteException((r['message'] ?? r['error'] ?? '登录失败').toString(),
          status: (r['status'] as int?) ?? 401);
    }
  }

  Future<Map<String, dynamic>> status() => getJson('/api/status');

  Future<List<Map<String, dynamic>>> listFiles(String dir) async {
    final Map<String, dynamic> r = await getJson('/api/files/list',
        query: <String, String>{if (dir.isNotEmpty) 'path': dir});
    if (r['ok'] != true) {
      throw RemoteException((r['message'] ?? r['error'] ?? '读取目录失败').toString(),
          status: r['status'] as int? ?? 0);
    }
    return ((r['items'] as List?) ?? <dynamic>[])
        .whereType<Map>()
        .map((Map e) => Map<String, dynamic>.from(e))
        .toList(growable: false);
  }

  Future<String> readFile(String path) async {
    final Map<String, dynamic> r =
        await getJson('/api/files/read', query: <String, String>{'path': path});
    if (r['ok'] != true) {
      throw RemoteException((r['message'] ?? r['error'] ?? '读取文件失败').toString(),
          status: r['status'] as int? ?? 0);
    }
    return (r['content'] ?? '').toString();
  }

  Future<Map<String, dynamic>> writeFile(String path, String content,
          {bool confirmed = false}) =>
      postJson('/api/files/write', <String, dynamic>{
        'path': path,
        'content': content,
        if (confirmed) 'confirmed': true,
      });

  Future<Map<String, dynamic>> confirmFile(String token) =>
      postJson('/api/confirm-file', <String, dynamic>{'confirm_token': token});

  Future<void> createFile(String path, [String content = '']) async {
    final Map<String, dynamic> r = await postJson('/api/files/create',
        <String, dynamic>{'path': path, 'content': content});
    if (r['ok'] != true) {
      throw RemoteException((r['message'] ?? r['error'] ?? '创建失败').toString(),
          status: r['status'] as int? ?? 0);
    }
  }

  Future<List<Map<String, dynamic>>> history(String path) async {
    final Map<String, dynamic> r = await getJson('/api/files/history',
        query: <String, String>{'path': path});
    return ((r['versions'] as List?) ?? <dynamic>[])
        .whereType<Map>()
        .map((Map e) => Map<String, dynamic>.from(e))
        .toList(growable: false);
  }

  Future<Map<String, dynamic>> undo(String path) =>
      postJson('/api/files/undo', <String, dynamic>{'path': path});

  Future<List<Map<String, dynamic>>> diff(String before, String after) async {
    final Map<String, dynamic> r = await postJson(
        '/api/files/diff', <String, dynamic>{'before': before, 'after': after});
    return ((r['diff'] as List?) ?? <dynamic>[])
        .whereType<Map>()
        .map((Map e) => Map<String, dynamic>.from(e))
        .toList(growable: false);
  }

  Future<List<Map<String, dynamic>>> models() async {
    final Map<String, dynamic> r = await getJson('/api/models');
    return ((r['models'] as List?) ?? <dynamic>[])
        .whereType<Map>()
        .map((Map e) => Map<String, dynamic>.from(e))
        .toList(growable: false);
  }

  Future<Map<String, dynamic>> configureModel(Map<String, dynamic> cfg) =>
      postJson('/api/models', <String, dynamic>{...cfg, 'id': 'default'});

  Future<Map<String, dynamic>> testModel() =>
      postJson('/api/models/test', <String, dynamic>{'id': 'default'});

  Future<Map<String, dynamic>> discoverModels() =>
      postJson('/api/models/discover', <String, dynamic>{'id': 'default'});

  Future<Map<String, dynamic>> skills() => getJson('/api/skills');

  Future<Map<String, dynamic>> saveSkill(Map<String, dynamic> skill) =>
      postJson('/api/skills/save', skill);

  Future<Map<String, dynamic>> deleteSkill(String id) =>
      postJson('/api/skills/delete', <String, dynamic>{'id': id});

  Future<Map<String, dynamic>> toggleSkill(String id, bool enabled) =>
      postJson('/api/skills/toggle',
          <String, dynamic>{'id': id, 'enabled': enabled});

  Future<Map<String, dynamic>> agents() => getJson('/api/agents');

  Future<Map<String, dynamic>> createAgent(Map<String, dynamic> spec) =>
      postJson('/api/agents', <String, dynamic>{'action': 'create', ...spec});

  Future<Map<String, dynamic>> deleteAgent(String id) =>
      postJson('/api/agents', <String, dynamic>{'action': 'delete', 'id': id});

  Future<Map<String, dynamic>> updateAgent(Map<String, dynamic> spec) =>
      postJson('/api/agents', <String, dynamic>{'action': 'update', ...spec});

  Future<void> assignAgent(String role, String agentId) async {
    final Map<String, dynamic> r = await postJson(
        '/api/agents', <String, dynamic>{'role': role, 'agent_id': agentId});
    if (r['ok'] != true) {
      throw RemoteException((r['message'] ?? r['error'] ?? '分配失败').toString(),
          status: r['status'] as int? ?? 0);
    }
  }

  Future<Map<String, dynamic>> submitRequirement(String requirement,
          {bool planMode = false,
          bool autoApply = false,
          List<Map<String, String>> history = const <Map<String, String>>[],
          List<String> attachments = const <String>[]}) =>
      postJson('/api/requirement', <String, dynamic>{
        'requirement': requirement,
        'plan_mode': planMode,
        'auto_apply': planMode && autoApply,
        if (history.isNotEmpty) 'history': history,
        if (attachments.isNotEmpty) 'attachments': attachments,
      });

  Future<Map<String, dynamic>> job(String id) =>
      getJson('/api/job', query: <String, String>{'id': id});

  Future<void> cancel() async {
    await postJson('/api/cancel', <String, dynamic>{});
  }

  Future<Map<String, dynamic>> tools() => getJson('/api/tools');

  Future<Map<String, dynamic>> plugins() => getJson('/api/plugins');

  Future<Map<String, dynamic>> pluginAction(String action, String id) =>
      postJson('/api/plugins/$action', <String, dynamic>{'id': id});

  Future<Map<String, dynamic>> installPlugin(String manifestJson) => postJson(
      '/api/plugins/install', <String, dynamic>{'manifest_json': manifestJson});

  Future<Map<String, dynamic>> pluginLoad(String id, String entry) => postJson(
      '/api/plugins/load', <String, dynamic>{'id': id, 'entry': entry});

  Future<Map<String, dynamic>> pluginPermission(
          String id, List<String> grant) =>
      postJson('/api/plugins/permission',
          <String, dynamic>{'id': id, 'grant': grant});

  void close() {
    _http.close(force: true);
  }
}

class RemoteException implements Exception {
  final String message;
  final int status;
  RemoteException(this.message, {this.status = 0});
  @override
  String toString() => message;
}
