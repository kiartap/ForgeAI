/// 无头模式网页服务。
///
/// 启动后运行核心服务、任务系统与网页服务；网页端结构与本地 UI 一致：
/// 项目 / 对话 / 计划 / 任务 / 代码差异 / 终端输出 / 日志。
/// 支持：创建项目、提交需求、确认危险操作、取消任务、切换 Agent。
/// 首次访问需输入 Token；登录失败/过期/服务停止/网络异常均有明确提示。

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../agents/master_agent.dart';
import '../bus/message_bus.dart';
import '../project/file_repository.dart';
import '../project/project.dart';
import '../project/project_manager.dart';
import '../security/permission_policy.dart';
import '../tools/logger.dart';
import 'server_config.dart';
import 'token_auth.dart';

class WebServer {
  final ServerConfig config;
  final TokenAuth auth;
  final MessageBus bus;
  final ProjectManager projects;
  final MasterAgent? master;
  final Logger logger;

  /// 文件操作权限策略：默认授予读写（项目根沙箱仍由 FileRepository 强制）。
  /// 危险操作（覆盖/删除/批量替换）通过 [confirm] 回调走二次确认令牌。
  late final PermissionPolicy filePolicy;

  /// 待确认的危险操作：token -> 描述。确认后执行并移除。
  final Map<String, _PendingFileOp> _pendingOps = <String, _PendingFileOp>{};

  HttpServer? _server;

  WebServer({
    required this.config,
    required this.auth,
    required this.bus,
    required this.projects,
    required this.logger,
    this.master,
    PermissionPolicy? filePolicy,
  }) {
    this.filePolicy = filePolicy ?? PermissionPolicy();
    // 文件读写能力默认开启；危险操作的确认在 API 层用令牌显式完成。
    this.filePolicy.grant(Permission.read);
    this.filePolicy.grant(Permission.write);
  }

  bool get isRunning => _server != null;

  Future<void> start() async {
    if (_server != null) return;
    _server = await HttpServer.bind(config.host, config.port);
    _server!.listen(_handle);
    logger.info('web', 'headless server started at ${config.accessUrl}');
  }

  Future<void> stop() async {
    await _server?.close(force: true);
    _server = null;
    logger.info('web', 'headless server stopped');
  }

  Future<void> _handle(HttpRequest req) async {
    final HttpResponse res = req.response;
    res.headers.set('Content-Type', 'application/json; charset=utf-8');
    // 基础安全响应头
    res.headers.set('X-Content-Type-Options', 'nosniff');
    res.headers.set('X-Frame-Options', 'DENY');
    try {
      final String path = req.uri.path;
      final String method = req.method;

      // 静态页面与登录接口无需鉴权
      if (path == '/' || path == '/index.html') {
        res.headers.set('Content-Type', 'text/html; charset=utf-8');
        res.write(_htmlPage());
        await res.close();
        return;
      }
      if (path == '/api/login' && method == 'POST') {
        await _login(req, res);
        return;
      }

      // 其余 API 需要 Token 会话
      final String? session = _sessionFrom(req);
      auth.authorize(session ?? '', clientId: _clientIp(req));

      if (path == '/api/status') {
        _json(res, <String, dynamic>{
          'running': isRunning,
          'url': config.accessUrl,
          'projects': projects.all.length,
          'active': projects.active?.toJson(),
        });
      } else if (path == '/api/projects' && method == 'GET') {
        _json(res, <String, dynamic>{
          'projects': projects.all.map((var p) => p.toJson()).toList(),
        });
      } else if (path == '/api/projects' && method == 'POST') {
        await _createProject(req, res);
      } else if (path == '/api/files/list' && method == 'GET') {
        await _handleFiles(req, res, 'list');
      } else if (path == '/api/files/read' && method == 'GET') {
        await _handleFiles(req, res, 'read');
      } else if (path == '/api/files/write' && method == 'POST') {
        await _handleFiles(req, res, 'write');
      } else if (path == '/api/files/create' && method == 'POST') {
        await _handleFiles(req, res, 'create');
      } else if (path == '/api/files/rename' && method == 'POST') {
        await _handleFiles(req, res, 'rename');
      } else if (path == '/api/files/delete' && method == 'POST') {
        await _handleFiles(req, res, 'delete');
      } else if (path == '/api/files/search' && method == 'GET') {
        await _handleFiles(req, res, 'search');
      } else if (path == '/api/confirm-file' && method == 'POST') {
        await _confirmFileOp(req, res);
      } else if (path == '/api/messages') {
        _json(res, <String, dynamic>{
          'messages': bus.history
              .map((var m) => m.toJson())
              .toList(growable: false),
        });
      } else if (path == '/api/tasks') {
        final List<Map<String, dynamic>> tasks = master == null
            ? <Map<String, dynamic>>[]
            : master!.queue.tasks
                .map((var t) => t.toJson())
                .toList(growable: false);
        _json(res, <String, dynamic>{'tasks': tasks});
      } else if (path == '/api/requirement' && method == 'POST') {
        await _submitRequirement(req, res);
      } else if (path == '/api/confirm' && method == 'POST') {
        _json(res, <String, dynamic>{
          'ok': true,
          'message': '危险操作已确认（由宿主执行）'
        });
      } else if (path == '/api/cancel' && method == 'POST') {
        master?.queue.cancelAll();
        _json(res, <String, dynamic>{'ok': true});
      } else if (path == '/api/agents' && method == 'POST') {
        await _switchAgent(req, res);
      } else if (path == '/api/token' && method == 'POST') {
        final String newToken = await auth.regenerateToken();
        _json(res, <String, dynamic>{
          'ok': true,
          'token': newToken,
          'note': '旧会话已失效，请使用新 Token 登录'
        });
      } else {
        res.statusCode = 404;
        _json(res, <String, dynamic>{'error': 'not_found', 'path': path});
      }
    } on AuthException catch (e) {
      res.statusCode = e.code == 'rate_limited' ? 429 : 401;
      _json(res, <String, dynamic>{'error': e.code, 'message': e.message});
    } catch (e) {
      res.statusCode = 500;
      _json(res, <String, dynamic>{
        'error': 'internal_error',
        'message': Logger.redact(e.toString())
      });
    }
  }

  String? _sessionFrom(HttpRequest req) {
    final Object? cookie = req.headers.value('cookie');
    if (cookie is String) {
      for (final String part in cookie.split(';')) {
        final String p = part.trim();
        if (p.startsWith('forgeai_session=')) {
          return p.substring('forgeai_session='.length);
        }
      }
    }
    return null;
  }

  String _clientIp(HttpRequest req) {
    String? ip = req.connectionInfo?.remoteAddress.address;
    if (config.reverseProxyHeader != null) {
      final String? forwarded = req.headers.value(config.reverseProxyHeader!);
      if (forwarded != null && forwarded.isNotEmpty) return forwarded.split(',').first.trim();
    }
    return ip ?? 'unknown';
  }

  Future<void> _login(HttpRequest req, HttpResponse res) async {
    final String body = await utf8.decoder.bind(req).join();
    Map<String, dynamic> data = <String, dynamic>{};
    try {
      data = jsonDecode(body) as Map<String, dynamic>;
    } catch (_) {}
    final String token = (data['token'] as String?) ?? '';
    try {
      final String session = auth.login(token);
      res.headers.add('Set-Cookie',
          'forgeai_session=$session; HttpOnly; SameSite=Strict; Path=/; Max-Age=${auth.sessionTtl.inSeconds}');
      _json(res, <String, dynamic>{'ok': true});
    } on AuthException catch (e) {
      res.statusCode = 401;
      _json(res, <String, dynamic>{'error': e.code, 'message': e.message});
    }
  }

  Future<void> _createProject(HttpRequest req, HttpResponse res) async {
    final String body = await utf8.decoder.bind(req).join();
    Map<String, dynamic> data = <String, dynamic>{};
    try {
      data = jsonDecode(body) as Map<String, dynamic>;
    } catch (_) {}
    final String id = (data['id'] as String?) ?? '';
    final String name = (data['name'] as String?) ?? '新项目';
    final String root = (data['root_path'] as String?) ?? '';
    if (id.isEmpty || root.isEmpty) {
      res.statusCode = 400;
      _json(res, <String, dynamic>{'error': 'invalid_argument'});
      return;
    }
    final project = projects.create(id: id, name: name, rootPath: root);
    _json(res, <String, dynamic>{'ok': true, 'project': project.toJson()});
  }

  // ─────────────────────────── 文件管理 API ───────────────────────────

  /// 根据请求里的 project_id 取得项目对应的文件仓储。
  /// 未指定时使用当前激活项目。
  FileRepository? _repoFor(Map<String, dynamic> data) {
    final String? id = data['project_id'] as String?;
    final Project? project = (id == null || id.isEmpty)
        ? projects.active
        : projects.all.firstWhere(
            (Project p) => p.id == id,
            orElse: () => projects.active as Project,
          );
    if (project == null) return null;
    return FileRepository(project: project, policy: filePolicy, logger: logger);
  }

  Future<Map<String, dynamic>> _readBody(HttpRequest req) async {
    final String body = await utf8.decoder.bind(req).join();
    try {
      return jsonDecode(body) as Map<String, dynamic>;
    } catch (_) {
      return <String, dynamic>{};
    }
  }

  Future<void> _handleFiles(
      HttpRequest req, HttpResponse res, String op) async {
    // GET 用 query 参数，POST 用 JSON body，统一合并到 data。
    final Map<String, dynamic> data = <String, dynamic>{};
    req.uri.queryParameters.forEach((String k, String v) => data[k] = v);
    if (req.method == 'POST') data.addAll(await _readBody(req));

    final FileRepository? repo = _repoFor(data);
    if (repo == null) {
      res.statusCode = 400;
      _json(res, <String, dynamic>{'error': 'no_project', 'message': '请先创建或打开项目'});
      return;
    }
    final String path = (data['path'] as String?) ?? '';
    try {
      switch (op) {
        case 'list':
          final String dir = (data['path'] as String?) ?? '';
          final List<Map<String, dynamic>> items = repo.list(dir).map((FileSystemEntity e) {
            final String name = e.path.split(RegExp(r'[\\/]')).last;
            return <String, dynamic>{
              'name': name,
              'path': pathOfProject(repo.project, e.path),
              'is_dir': e is Directory,
            };
          }).toList();
          _json(res, <String, dynamic>{'ok': true, 'items': items});
          return;

        case 'read':
          if (path.isEmpty) {
            res.statusCode = 400;
            _json(res, <String, dynamic>{'error': 'invalid_argument', 'message': '缺少 path'});
            return;
          }
          _json(res, <String, dynamic>{'ok': true, 'path': path, 'content': repo.read(path)});
          return;

        case 'create':
          if (path.isEmpty) {
            res.statusCode = 400;
            _json(res, <String, dynamic>{'error': 'invalid_argument', 'message': '缺少 path'});
            return;
          }
          repo.create(path, content: (data['content'] as String?) ?? '');
          _json(res, <String, dynamic>{'ok': true, 'path': path, 'created': true});
          return;

        case 'write':
          if (path.isEmpty) {
            res.statusCode = 400;
            _json(res, <String, dynamic>{'error': 'invalid_argument', 'message': '缺少 path'});
            return;
          }
          final bool exists = File(repo.resolve(path)).existsSync();
          if (exists && (data['confirmed'] as bool?) != true) {
            // 覆盖已有文件：生成确认令牌，要求二次确认。
            final String token = _newConfirmToken();
            _pendingOps[token] = _PendingFileOp(
                op: 'write', projectId: repo.project.id, path: path,
                content: (data['content'] as String?) ?? '');
            res.statusCode = 409;
            _json(res, <String, dynamic>{
              'error': 'confirmation_required',
              'confirm_token': token,
              'message': '文件已存在，覆盖需确认',
            });
            return;
          }
          repo.write(path, (data['content'] as String?) ?? '', confirmed: exists);
          _json(res, <String, dynamic>{'ok': true, 'path': path, 'written': true});
          return;

        case 'rename':
          final String from = (data['from'] as String?) ?? '';
          final String to = (data['to'] as String?) ?? '';
          if (from.isEmpty || to.isEmpty) {
            res.statusCode = 400;
            _json(res, <String, dynamic>{'error': 'invalid_argument'});
            return;
          }
          repo.rename(from, to);
          _json(res, <String, dynamic>{'ok': true, 'from': from, 'to': to});
          return;

        case 'delete':
          if (path.isEmpty) {
            res.statusCode = 400;
            _json(res, <String, dynamic>{'error': 'invalid_argument'});
            return;
          }
          if ((data['confirmed'] as bool?) != true) {
            final String token = _newConfirmToken();
            _pendingOps[token] =
                _PendingFileOp(op: 'delete', projectId: repo.project.id, path: path);
            res.statusCode = 409;
            _json(res, <String, dynamic>{
              'error': 'confirmation_required',
              'confirm_token': token,
              'message': '删除操作不可逆，需确认',
            });
            return;
          }
          repo.delete(path, confirmed: true);
          _json(res, <String, dynamic>{'ok': true, 'path': path, 'deleted': true});
          return;

        case 'search':
          final String needle = (data['q'] as String?) ?? '';
          if (needle.isEmpty) {
            res.statusCode = 400;
            _json(res, <String, dynamic>{'error': 'invalid_argument'});
            return;
          }
          final List<String> rawHits = repo.search(needle);
          final List<String> hits = rawHits
              .map((String h) => _hideProjectRoot(repo.project, h))
              .toList(growable: false);
          _json(res, <String, dynamic>{
            'ok': true,
            'hits': hits,
          });
          return;
      }
    } on FileAccessException catch (e) {
      res.statusCode = 400;
      _json(res, <String, dynamic>{'error': 'file_access_denied', 'message': e.message});
      return;
    }
    res.statusCode = 400;
    _json(res, <String, dynamic>{'error': 'unknown_op', 'op': op});
  }

  Future<void> _confirmFileOp(HttpRequest req, HttpResponse res) async {
    final Map<String, dynamic> data = await _readBody(req);
    final String token = (data['confirm_token'] as String?) ?? '';
    final _PendingFileOp? pending = _pendingOps.remove(token);
    if (pending == null) {
      res.statusCode = 400;
      _json(res, <String, dynamic>{'error': 'invalid_token', 'message': '确认令牌无效或已过期'});
      return;
    }
    final Project? project = projects.all.firstWhere(
      (Project p) => p.id == pending.projectId,
      orElse: () => projects.active as Project,
    );
    if (project == null) {
      res.statusCode = 400;
      _json(res, <String, dynamic>{'error': 'no_project'});
      return;
    }
    final FileRepository repo =
        FileRepository(project: project, policy: filePolicy, logger: logger);
    try {
      if (pending.op == 'write') {
        repo.write(pending.path, pending.content ?? '', confirmed: true);
      } else if (pending.op == 'delete') {
        repo.delete(pending.path, confirmed: true);
      }
      _json(res, <String, dynamic>{'ok': true, 'op': pending.op, 'path': pending.path});
    } on FileAccessException catch (e) {
      res.statusCode = 400;
      _json(res, <String, dynamic>{'error': 'file_access_denied', 'message': e.message});
    }
  }

  String _newConfirmToken() {
    final int t = DateTime.now().microsecondsSinceEpoch;
    return 'cf-${t.toRadixString(36)}-${_pendingOps.length}';
  }

  /// 返回相对项目根的路径，避免把宿主绝对路径暴露给网页端。
  String pathOfProject(Project project, String absPath) =>
      _hideProjectRoot(project, absPath);

  /// 把文本中出现的宿主绝对路径替换为项目相对路径（用于 search 的 "path:line: text"）。
  String _hideProjectRoot(Project project, String text) {
    final String root = project.rootPath.replaceAll('\\', '/');
    return text.replaceAll('$root/', '');
  }

  Future<void> _submitRequirement(HttpRequest req, HttpResponse res) async {
    if (master == null) {
      res.statusCode = 503;
      _json(res, <String, dynamic>{'error': 'master_agent_unavailable'});
      return;
    }
    final String body = await utf8.decoder.bind(req).join();
    Map<String, dynamic> data = <String, dynamic>{};
    try {
      data = jsonDecode(body) as Map<String, dynamic>;
    } catch (_) {}
    final String requirement = (data['requirement'] as String?) ?? '';
    if (requirement.isEmpty) {
      res.statusCode = 400;
      _json(res, <String, dynamic>{'error': 'empty_requirement'});
      return;
    }
    final Plan plan = await master!.makePlan(requirement);
    _json(res, <String, dynamic>{'ok': true, 'plan': plan.toJson()});
  }

  Future<void> _switchAgent(HttpRequest req, HttpResponse res) async {
    if (master == null) {
      res.statusCode = 503;
      _json(res, <String, dynamic>{'error': 'master_agent_unavailable'});
      return;
    }
    final String body = await utf8.decoder.bind(req).join();
    Map<String, dynamic> data = <String, dynamic>{};
    try {
      data = jsonDecode(body) as Map<String, dynamic>;
    } catch (_) {}
    final String role = (data['role'] as String?) ?? '';
    final String agentId = (data['agent_id'] as String?) ?? '';
    master!.roleAssignments[role] = agentId;
    _json(res, <String, dynamic>{'ok': true});
  }

  void _json(HttpResponse res, Object data) {
    res.headers.set('Content-Type', 'application/json; charset=utf-8');
    res.write(jsonEncode(data));
    res.close();
  }

  /// 网页 UI：与本地 UI 一致的四大区域（对话/计划任务/文件代码/终端日志）。
  /// 页面资源独立于代码存放，避免 Dart 字符串与 JS 模板语法冲突。
  String _htmlPage() {
    // 多候选路径：core 包内运行、headless 包运行、或显式 webRoot。
    const List<String> candidates = <String>[
      'lib/src/headless/console.html',
      '../core/lib/src/headless/console.html',
      'core/lib/src/headless/console.html',
    ];
    for (final String c in candidates) {
      final File f = File(c);
      if (f.existsSync()) return f.readAsStringSync();
    }
    return '<!DOCTYPE html><html lang="zh-CN"><head><meta charset="utf-8"><title>ForgeAI</title></head>'
        '<body><h2>ForgeAI 无头控制台</h2><p>网页资源未找到，请用 --web-root 指定 core/lib/src/headless 目录。</p></body></html>';
  }
}

/// 待二次确认的文件操作。确认令牌一次性，确认后立即移除。
class _PendingFileOp {
  final String op;
  final String projectId;
  final String path;
  final String? content;

  const _PendingFileOp({
    required this.op,
    required this.projectId,
    required this.path,
    this.content,
  });
}
