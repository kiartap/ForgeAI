/// 无头模式网页服务。
///
/// 启动后运行核心服务、任务系统与网页服务；网页端结构与本地 UI 一致：
/// 项目 / 对话 / 计划 / 任务 / 代码差异 / 终端输出 / 日志。
/// 支持：创建项目、提交需求、确认危险操作、取消任务、切换 Agent。
/// 首次访问需输入 Token；登录失败/过期/服务停止/网络异常均有明确提示。

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import '../agents/agent.dart';
import '../agents/master_agent.dart';
import '../agents/sub_agent.dart';
import '../agents/supervisor.dart';
import '../agents/prompt_hooks.dart';
import '../bus/message_bus.dart';
import '../build/build_environment.dart';
import '../build/build_result.dart';
import '../build/docker_environment.dart';
import '../build/native_environment.dart';
import '../models/model_client.dart';
import '../project/skill_registry.dart';
import '../terminal/env_record.dart';
import '../terminal/toolchain.dart';
import '../models/model_config.dart';
import '../models/context_catalog.dart';
import '../rpc/message_schema.dart';
import '../runtime/activity_merge.dart';
import '../workspace/media_tools.dart';
import 'job_reply.dart';
import '../models/model_manager.dart';
import '../plugins/agent_tool_registry.dart';
import '../plugins/mcp_client.dart';
import '../agents/self_config_tools.dart';
import '../plugins/mcp_config.dart';
import '../plugins/plugin.dart';
import '../plugins/plugin_host.dart';
import '../plugins/plugin_runner.dart';
import '../project/file_repository.dart';
import '../project/project.dart';
import '../project/project_manager.dart';
import '../project/repo_map.dart';
import '../project/workspace_context.dart';
import '../rpc/json_rpc.dart';
import '../security/disk_secret_store.dart';
import '../security/permission_policy.dart';
import '../tasks/task.dart';
import '../tools/logger.dart';
import '../workspace/workspace.dart';
import '../workspace/code_tool.dart';
import 'server_config.dart';
import 'session_store.dart';
import 'token_auth.dart';

class WebServer {
  final ServerConfig config;
  final TokenAuth auth;
  final MessageBus bus;
  final ProjectManager projects;
  final MasterAgent? master;
  final Logger logger;

  /// 模型管理器（可由 API 动态配置）。
  final ModelManager models;

  /// 磁盘密钥库：API 保存 Key 时加密落盘，绝不写明文。
  final DiskSecretStore secrets;

  /// 插件管理器（真实生命周期状态）。
  final PluginManager pluginManager;

  /// 插件宿主能力中心（暴露文件/模型/终端/通知等能力给插件）。
  late final PluginHost pluginHost;

  /// 插件加载器（真正运行 Dart 插件入口）。
  late final PluginRunner pluginRunner;

  /// 插件工具注册中心：插件登记工具，主控 Agent 通过 function calling 调用。
  late final AgentToolRegistry toolRegistry;

  /// 提示词钩子注册中心：插件可改写主控/子 Agent 的提示词。
  late final PromptHookRegistry promptHooks;

  /// MCP server 管理：把外部 server（filesystem / sqlite / playwright…）的工具
  /// 注册进 [toolRegistry]，模型即可直接调用。
  late final McpManager mcp = McpManager(logger: logger);

  /// MCP 首次加载完成信号：任务启动前等它，避免首批任务拿不到 MCP 工具。
  Completer<void>? _mcpReady;

  /// MCP 配置存储（数据目录 `mcp.json`）。
  McpConfigStore? mcpStore;

  /// 代码工具（可选，由 serve.dart 注入），动态创建的子 Agent 也复用它。
  CodeTool? codeTool;

  /// 插件主动通知的最近记录（供 UI 拉取）。
  final List<Map<String, dynamic>> _pluginNotifications =
      <Map<String, dynamic>>[];

  /// 文件操作权限策略：默认授予读写（项目根沙箱仍由 FileRepository 强制）。
  /// 危险操作（覆盖/删除/批量替换）通过 [confirm] 回调走二次确认令牌。
  late final PermissionPolicy filePolicy;

  /// 待确认的危险操作：token -> 描述。确认后执行并移除。
  /// 令牌使用密码学随机数生成，2 分钟过期，最多保留 100 条，防重放/防内存膨胀。
  final Map<String, _PendingFileOp> _pendingOps = <String, _PendingFileOp>{};
  static const Duration _pendingOpTtl = Duration(minutes: 2);
  static const int _maxPendingOps = 100;
  final Random _secureRandom = Random.secure();

  /// 模型配置持久化回调（由宿主注入，写盘位置由宿主决定）。
  final void Function()? onModelsChanged;

  /// 可选的网页资源目录（--web-root）。
  String? webRoot;

  /// 数据目录（由 serve.dart 注入）：动态子 Agent 持久化到 agents.json。
  String? dataDir;

  /// 是否持久化完整对话上下文（关闭时只保存 Agent 定义、继承关系与总结）。
  bool persistAgentContext = true;

  /// 动态创建/恢复的子 Agent id 集合（只持久化这些，不含内置角色 Agent）。
  final Set<String> _dynamicAgentIds = <String>{};
  bool _agentsLoaded = false;

  /// 异步需求任务：job id -> 状态。保留最近 50 个。
  /// 会话持久化（消息 + 最近任务快照），刷新/重启不丢对话。
  late final SessionStore sessionStore = SessionStore(dataDir: dataDir);

  final Map<String, _RequirementJob> _jobs = <String, _RequirementJob>{};
  final Map<String, String> _jobSessions = <String, String>{};
  String? _activeJobId;
  static const int _maxJobs = 50;

  /// 按项目缓存工作区，保证 Agent 写代码与 Web API 看到同一份版本历史。
  final Map<String, Workspace> _workspaces = <String, Workspace>{};

  /// 注入外部创建的工作区（如 serve.dart 中供 CodeTool 使用的实例）。
  void registerWorkspace(Project project, Workspace workspace) {
    _workspaces[project.id] = workspace;
    _lastWorkspace = workspace;
  }

  HttpServer? _server;

  WebServer({
    required this.config,
    required this.auth,
    required this.bus,
    required this.projects,
    required this.logger,
    required this.models,
    required this.secrets,
    PluginManager? pluginManager,
    this.master,
    PermissionPolicy? filePolicy,
    this.onModelsChanged,
    this.dataDir,
  }) : pluginManager = pluginManager ?? PluginManager() {
    // 工具注册中心：callTool 延迟引用 pluginRunner（构造时尚未赋值，运行时才调用）。
    toolRegistry = AgentToolRegistry(
      callTool: (String pluginId, String method, Object? params) async {
        final RpcMessage resp =
            await pluginRunner.call(pluginId, method, params);
        if (resp.type == RpcMessageType.error) {
          return <String, dynamic>{
            'error':
                resp.error ?? <String, dynamic>{'message': 'tool call failed'},
          };
        }
        // 直接回传插件的原始返回；SDK 的 {ok,result}/{ok,error} 包装由
        // AgentToolRegistry.invoke 统一解析，避免此处重复解包。
        return resp.result;
      },
      hasPermission: (String pluginId, String permission) =>
          this.pluginManager.hasPermission(pluginId, permission),
    );

    promptHooks = PromptHookRegistry(
      callPlugin: (String pluginId, String method, Object? params) async {
        final RpcMessage resp =
            await pluginRunner.call(pluginId, method, params);
        if (resp.type == RpcMessageType.error) {
          return <String, dynamic>{'error': resp.error};
        }
        return resp.result;
      },
      hasPermission: (String pluginId, String permission) =>
          this.pluginManager.hasPermission(pluginId, permission),
      logger: logger,
    );
    pluginHost = PluginHost(
      manager: this.pluginManager,
      models: models,
      logger: logger,
      workspaceFor: () =>
          _workspaces.values.isEmpty ? null : _workspaces.values.first,
      onNotification: (PluginNotification n) {
        _pluginNotifications.add(n.toJson());
        if (_pluginNotifications.length > 200) {
          _pluginNotifications.removeAt(0);
        }
        logger.info('plugin:${n.pluginId}', 'notify ${n.method}');
      },
      toolRegistry: toolRegistry,
      promptHooks: promptHooks,
    );
    pluginRunner = PluginRunner(
      manager: this.pluginManager,
      logger: logger,
      pluginRoot: Platform.environment['FORGEAI_PLUGIN_ROOT'],
      host: pluginHost,
    );
    // 把工具注册中心与提示词钩子注入主控 Agent 及其所有子 Agent。
    master?.attachToolRegistry(toolRegistry);
    master?.attachPromptHooks(promptHooks);
    // 项目规约（AGENTS.md）+ 仓库地图：按当前项目根的实时内容生成，
    // 主控拆任务与子 Agent 动手前都能看到真实目录与符号。
    master?.attachContextProvider((String taskText) {
      final Project? project =
          projects.active ?? (projects.all.isEmpty ? null : projects.all.first);
      if (project == null) return '';
      return _contextFor(project.rootPath).forTask(taskText);
    });
    // 工具箱：探测系统命令、把数据目录 bin 与用户配置目录插进 PATH。
    Toolchain.configure(
        dataDir: dataDir, extraPaths: Toolchain.readExtraPaths(dataDir));
    // MCP：数据目录下 mcp.json 里的 server 启动后自动注册工具。
    final String? dir = dataDir;
    if (dir != null && dir.isNotEmpty) {
      mcpStore = McpConfigStore('$dir/mcp.json', logger: logger);
      _mcpReady = Completer<void>();
      unawaited(_bootstrapMcp());
    }
    this.filePolicy = filePolicy ?? PermissionPolicy();
    // 读写与终端能力默认开启：Agent 需要自己干活、自己装工具。
    // 危险操作的确认在 API 层用令牌显式完成。
    this.filePolicy.grant(Permission.read);
    this.filePolicy.grant(Permission.write);
    this.filePolicy.grant(Permission.terminal);
    // 自我配置工具：技能 / MCP / 环境装着走，模型遇到缺口能自己补。
    registerSelfConfigTools(
      toolRegistry,
      policy: this.filePolicy,
      skills: _skills,
      mcp: mcp,
      mcpStore: mcpStore,
      reloadMcp: _bootstrapMcp,
      dataDir: dataDir,
    );
  }

  /// 启动时连接 mcp.json 中启用的 server。失败只记日志，不影响主服务。
  Future<void> _bootstrapMcp() async {
    final McpConfigStore? store = mcpStore;
    if (store == null) return;
    try {
      final List<McpServerConfig> configs = store.load();
      if (configs.isEmpty) return;
      await mcp.load(configs, registry: toolRegistry);
      logger.info('mcp', '已加载 ${configs.length} 个 MCP server');
    } catch (e) {
      logger.warn('mcp', 'MCP 初始化失败: ${Logger.redact(e.toString())}');
    } finally {
      final Completer<void>? ready = _mcpReady;
      if (ready != null && !ready.isCompleted) ready.complete();
    }
  }

  /// 当前项目的技能库（没有项目时返回 null）。
  SkillRegistry? _skills() {
    final Project? project =
        projects.active ?? (projects.all.isEmpty ? null : projects.all.first);
    if (project == null) return null;
    return _contextFor(project.rootPath).skills;
  }

  /// 每个项目根一个上下文对象（内部缓存仓库扫描与规约读取）。
  final Map<String, WorkspaceContext> _contexts = <String, WorkspaceContext>{};

  WorkspaceContext _contextFor(String root) => _contexts.putIfAbsent(
      RepoMapBuilder.normalizeRoot(root), () => WorkspaceContext(root: root));

  /// 为指定项目构建工作区。
  /// AI 编辑走版本快照可回退；删除等不可逆操作由文件 API 的确认令牌把关。
  Workspace workspaceFor(Project project) => _workspaces.putIfAbsent(
      project.id,
      () => Workspace(
            project: project,
            policy: filePolicy,
            logger: logger,
            // 无头端没有弹窗可点：覆盖已有文件直接放行，靠写前快照兜底回滚。
            // 之前这里为 null，导致 AI 改不动已存在的文件（只能新建）。
            requestConfirm: (String path, String op, String detail) async {
              logger.info('workspace', 'auto-confirm $op $path ($detail)');
              return true;
            },
          ));

  /// 最近一次激活的工作区（任务串行执行，计划模式直接用它）。
  Workspace? _lastWorkspace;

  File? _agentsFile() {
    final String? dir = dataDir;
    if (dir == null || dir.trim().isEmpty) return null;
    return File('$dir${Platform.pathSeparator}agents.json');
  }

  /// 从数据目录恢复动态子 Agent（无头服务重启不丢）。
  Future<void> loadPersistedAgents() async {
    if (_agentsLoaded || master == null) return;
    _agentsLoaded = true;
    final File? f = _agentsFile();
    if (f == null || !f.existsSync()) return;
    try {
      final Object? decoded = jsonDecode(f.readAsStringSync());
      if (decoded is! Map) return;
      final Object? list = decoded['agents'];
      if (list is! List) return;
      for (final Object? raw in list) {
        if (raw is! Map) continue;
        final Map<String, dynamic> m = Map<String, dynamic>.from(raw);
        final String id = (m['id'] ?? '').toString().trim();
        if (id.isEmpty || master!.subAgents.any((SubAgent a) => a.id == id)) {
          continue;
        }
        final String role = (m['role'] ?? '').toString().trim();
        final bool coding = role == 'code' || role == 'review';
        final SubAgent? a = SubAgent.fromStorageJson(
          m,
          bus: bus,
          models: models,
          logger: logger,
          codeTool: coding ? codeTool : null,
          targetPath: coding ? 'generated_output.txt' : null,
          toolRegistry: toolRegistry,
          promptHooks: promptHooks,
        );
        if (a == null) continue;
        master!.registerSubAgent(a);
        _dynamicAgentIds.add(a.id);
      }
      logger.info('agent', '已恢复 ${_dynamicAgentIds.length} 个持久化子 Agent');
    } catch (e) {
      logger.warn('agent', '恢复持久化子 Agent 失败: ${Logger.redact(e.toString())}');
    }
  }

  /// 保存动态子 Agent 定义/继承关系/总结/可选上下文到数据目录（原子写入）。
  void _saveAgents() {
    final MasterAgent? m = master;
    final File? f = _agentsFile();
    if (m == null || f == null) return;
    try {
      final List<Map<String, dynamic>> agents = m.subAgents
          .where((SubAgent a) => _dynamicAgentIds.contains(a.id))
          .map((SubAgent a) =>
              a.toStorageJson(includeContext: persistAgentContext))
          .toList(growable: false);
      if (!f.parent.existsSync()) f.parent.createSync(recursive: true);
      final File tmp = File('${f.path}.tmp');
      tmp.writeAsStringSync(jsonEncode(<String, dynamic>{
        'version': 1,
        'include_context': persistAgentContext,
        'agents': agents,
      }));
      tmp.renameSync(f.path);
    } catch (e) {
      logger.warn('agent', '保存动态子 Agent 失败: ${Logger.redact(e.toString())}');
    }
  }

  bool get isRunning => _server != null;

  Future<void> start() async {
    if (_server != null) return;
    if (config.https) {
      if (config.certPath == null || config.keyPath == null) {
        throw StateError('启用 HTTPS 必须提供证书与私钥路径（--cert / --key）');
      }
      final SecurityContext ctx = SecurityContext()
        ..useCertificateChain(config.certPath!)
        ..usePrivateKey(config.keyPath!);
      _server = await HttpServer.bindSecure(config.host, config.port, ctx);
    } else {
      _server = await HttpServer.bind(config.host, config.port);
    }
    _server!.listen(_handle);
    logger.info('web', 'headless server started at ${config.accessUrl}');
  }

  Future<void> stop() async {
    sessionStore.save();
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
      } else if (path == '/api/attachments' && method == 'POST') {
        await _handleAttachmentUpload(req, res);
      } else if (path == '/api/files/blob' && method == 'GET') {
        await _handleBlob(req, res);
      } else if (path == '/api/files/search' && method == 'GET') {
        await _handleFiles(req, res, 'search');
      } else if (path == '/api/files/diff' && method == 'POST') {
        await _handleDiff(req, res);
      } else if (path == '/api/files/undo' && method == 'POST') {
        await _handleVersion(req, res, 'undo');
      } else if (path == '/api/files/rollback' && method == 'POST') {
        await _handleVersion(req, res, 'rollback');
      } else if (path == '/api/files/history' && method == 'GET') {
        await _handleVersion(req, res, 'history');
      } else if (path == '/api/confirm-file' && method == 'POST') {
        await _confirmFileOp(req, res);
      } else if (path == '/api/models' && method == 'GET') {
        _json(res, <String, dynamic>{
          'models': models.all.map((ModelConfig c) => c.toJson()).toList(),
        });
      } else if (path == '/api/models' && method == 'POST') {
        await _configureModel(req, res);
      } else if (path == '/api/models/discover' && method == 'POST') {
        await _discoverModels(req, res);
      } else if (path == '/api/models/test' && method == 'POST') {
        await _testModel(req, res);
      } else if (path == '/api/build' && method == 'POST') {
        await _handleBuild(req, res);
      } else if (path == '/api/plugins' && method == 'GET') {
        _json(res, <String, dynamic>{
          'plugins': pluginManager.all
              .map((PluginState p) => <String, dynamic>{
                    'id': p.manifest.id,
                    'name': p.manifest.name,
                    'version': p.manifest.version,
                    'phase': p.phase.name,
                    'permissions': p.grantedPermissions.toList(),
                  })
              .toList(),
        });
      } else if (path == '/api/plugins/install' && method == 'POST') {
        await _installPlugin(req, res);
      } else if (path == '/api/plugins/load' && method == 'POST') {
        await _loadPlugin(req, res);
      } else if (path == '/api/plugins/disable' && method == 'POST') {
        final String id = (await _readBody(req))['id'] as String? ?? '';
        pluginManager.disable(id);
        promptHooks.unregister(id);
        _json(res, <String, dynamic>{
          'ok': true,
          'phase': pluginManager.get(id)?.phase.name ?? 'not_found'
        });
      } else if (path == '/api/plugins/unload' && method == 'POST') {
        final String id = (await _readBody(req))['id'] as String? ?? '';
        await pluginRunner.unload(id);
        toolRegistry.unregister(id);
        promptHooks.unregister(id);
        _json(res, <String, dynamic>{
          'ok': true,
          'phase': pluginManager.get(id)?.phase.name ?? 'not_found'
        });
      } else if (path == '/api/plugins/capabilities' && method == 'GET') {
        // 宿主暴露给插件的能力目录（方法名 / 所需权限 / 说明）。
        _json(res, <String, dynamic>{
          'capabilities': pluginHost.capabilitiesJson(),
        });
      } else if (path == '/api/plugins/notifications' && method == 'GET') {
        _json(res, <String, dynamic>{
          'notifications':
              List<Map<String, dynamic>>.from(_pluginNotifications),
        });
      } else if (path == '/api/plugins/call' && method == 'POST') {
        // 宿主主动调用插件方法：body { id, method, params? }。
        final Map<String, dynamic> data = await _readBody(req);
        final String id = data['id'] as String? ?? '';
        final String methodName = data['method'] as String? ?? '';
        if (id.isEmpty || methodName.isEmpty) {
          res.statusCode = 400;
          _json(res, <String, dynamic>{
            'error': 'invalid_argument',
            'message': '缺少 id 或 method'
          });
        } else {
          final RpcMessage reply =
              await pluginRunner.call(id, methodName, data['params']);
          _json(res, <String, dynamic>{
            'ok': reply.type == RpcMessageType.result,
            'result': reply.result,
            'error': reply.error,
          });
        }
      } else if (path == '/api/plugins/permission' && method == 'POST') {
        // body: { id, grant: [permissions] } —— 用户授权（仅授予 manifest 声明的权限）。
        final Map<String, dynamic> data = await _readBody(req);
        final String id = data['id'] as String? ?? '';
        final List<String> grant = (data['grant'] as List<dynamic>?)
                ?.map((dynamic e) => e.toString())
                .toList() ??
            <String>[];
        pluginManager.authorize(id, grant);
        final PluginState? s = pluginManager.get(id);
        _json(res, <String, dynamic>{
          'ok': s != null,
          'granted': s?.grantedPermissions.toList() ?? <String>[],
        });
      } else if (path == '/api/tools' && method == 'GET') {
        // 已注册的插件工具（供 UI 展示与调试）。
        _json(res, <String, dynamic>{
          'tools': toolRegistry.toJsonList(),
          'count': toolRegistry.count,
        });
      } else if (path == '/api/tools/call' && method == 'POST') {
        // 直接调用某个插件工具：body { name, arguments? }。
        final Map<String, dynamic> data = await _readBody(req);
        final String name = data['name'] as String? ?? '';
        final Map<String, dynamic> args = data['arguments'] is Map
            ? Map<String, dynamic>.from(data['arguments'] as Map)
            : <String, dynamic>{};
        if (name.isEmpty || toolRegistry.get(name) == null) {
          res.statusCode = 404;
          _json(
              res, <String, dynamic>{'error': 'tool_not_found', 'name': name});
        } else {
          final ToolInvocationResult r =
              await toolRegistry.invoke(ToolCall('api', name, args));
          _json(res, <String, dynamic>{
            'ok': r.ok,
            'result': r.value,
            'error': r.error,
          });
        }
      } else if (path == '/api/tools/unregister' && method == 'POST') {
        final Map<String, dynamic> data = await _readBody(req);
        final String pluginId = data['plugin_id'] as String? ?? '';
        final int removed =
            toolRegistry.unregister(pluginId, data['name'] as String?);
        _json(res, <String, dynamic>{'ok': true, 'removed': removed});
      } else if (path == '/api/sessions' && method == 'GET') {
        _json(res, <String, dynamic>{
          'sessions': sessionStore.summaries(),
          'active_job_id': _activeJobId,
        });
      } else if (path == '/api/sessions' && method == 'POST') {
        final Map<String, dynamic> body = await _readBody(req);
        final String title = (body['title'] ?? '新会话').toString();
        final Map<String, dynamic> session = sessionStore.create(title: title);
        _json(res,
            <String, dynamic>{'ok': true, 'session': _sessionJson(session)});
      } else if (path == '/api/session' && method == 'GET') {
        final String id = req.uri.queryParameters['id'] ?? '';
        final Map<String, dynamic>? session = sessionStore.get(id);
        if (session == null) {
          res.statusCode = 404;
          _json(res, <String, dynamic>{'error': 'session_not_found', 'id': id});
        } else {
          _json(res,
              <String, dynamic>{'ok': true, 'session': _sessionJson(session)});
        }
      } else if (path == '/api/session' && method == 'DELETE') {
        final String id = req.uri.queryParameters['id'] ?? '';
        final bool ok = sessionStore.delete(id);
        _json(res, <String, dynamic>{'ok': ok});
      } else if (path == '/api/messages') {
        _json(res, <String, dynamic>{
          'messages':
              bus.history.map((var m) => m.toJson()).toList(growable: false),
        });
      } else if (path == '/api/tasks') {
        final List<Map<String, dynamic>> tasks = master == null
            ? <Map<String, dynamic>>[]
            : master!.queue.tasks
                .map((var t) => t.toJson())
                .toList(growable: false);
        _json(res, <String, dynamic>{'tasks': tasks});
      } else if (path == '/api/task' && method == 'POST') {
        await _handleTaskAction(req, res);
      } else if (path == '/api/requirement' && method == 'POST') {
        await _submitRequirement(req, res);
      } else if (path == '/api/jobs' && method == 'GET') {
        _json(res, <String, dynamic>{
          'jobs': _jobs.values
              .map((_RequirementJob j) => j.toSummaryJson())
              .toList(growable: false),
          'active': _activeJobId,
        });
      } else if (path == '/api/events' && method == 'GET') {
        await _handleEvents(req, res);
      } else if (path == '/api/job' && method == 'GET') {
        final String id = req.uri.queryParameters['id'] ?? '';
        final _RequirementJob? job = _jobs[id];
        if (job == null) {
          res.statusCode = 404;
          _json(res, <String, dynamic>{'error': 'job_not_found', 'id': id});
        } else {
          _json(res, job.toJson(master?.queue.tasks));
        }
      } else if (path == '/api/confirm' && method == 'POST') {
        _json(res, <String, dynamic>{'ok': true, 'message': '危险操作已确认（由宿主执行）'});
      } else if (path == '/api/cancel' && method == 'POST') {
        master?.queue.cancelAll();
        final _RequirementJob? job = _activeJob;
        if (job != null && job.state == 'running') {
          job.state = 'cancelled';
          job.finishedAt = DateTime.now();
        }
        _json(res, <String, dynamic>{'ok': true});
      } else if (path == '/api/supervisor' && method == 'GET') {
        _json(res, <String, dynamic>{
          'ok': true,
          'supervisor': master?.supervisor.toJson() ??
              SupervisorConfig().toJson(),
        });
      } else if (path == '/api/supervisor' && method == 'POST') {
        final Map<String, dynamic> data = await _readBody(req);
        // 只改传上来的字段，没传的沿用当前值（否则前端只改一个开关会把别的参数重置）。
        final SupervisorConfig base = master?.supervisor ?? SupervisorConfig();
        final SupervisorConfig next = SupervisorConfig.fromJson(
            <String, dynamic>{...base.toJson(), ...data});
        master?.supervisor = next;
        // 已在跑的 Agent 也要拿到新的层级上限。
        for (final SubAgent a in master?.subAgents ?? <SubAgent>[]) {
          master?.attachDelegate(a);
        }
        _json(res, <String, dynamic>{
          'ok': true,
          'supervisor': next.toJson(),
        });
      } else if (path == '/api/agents' && method == 'GET') {
        _json(res, <String, dynamic>{
          'agents': master?.subAgents
                  .map((SubAgent a) => <String, dynamic>{
                        ...a.toJson(),
                        'builtin': a.id == 'sub-${a.role}',
                      })
                  .toList(growable: false) ??
              <Map<String, dynamic>>[],
          'assignments': master?.roleAssignments ?? <String, String>{},
          'hook_stages':
              PromptHookRegistry.allowedStages.toList(growable: false),
          'prompt_hooks': promptHooks.toJsonList(),
          'hook_traces': promptHooks.tracesToJson(limit: 10),
          'persisted': _agentsFile() != null,
          'persist_context': persistAgentContext,
        });
      } else if (path == '/api/agents' && method == 'POST') {
        await _switchAgent(req, res);
      } else if (path == '/api/prompt-hooks' && method == 'GET') {
        _json(res, <String, dynamic>{
          'hooks': promptHooks.toJsonList(),
          'stages': PromptHookRegistry.allowedStages.toList(growable: false),
          'traces': promptHooks.tracesToJson(limit: 50),
        });
      } else if (path == '/api/prompt-hooks/preview' && method == 'POST') {
        await _previewPromptHooks(req, res);
      } else if (path == '/api/prompt-hooks/clear' && method == 'POST') {
        promptHooks.clearTraces();
        _json(res, <String, dynamic>{'ok': true});
      } else if (path == '/api/mcp' && method == 'GET') {
        _json(res, <String, dynamic>{
          'servers': mcp.toJsonList(),
          'config_path': mcpStore?.filePath,
        });
      } else if (path == '/api/mcp/reload' && method == 'POST') {
        await _bootstrapMcp();
        _json(res, <String, dynamic>{'ok': true, 'servers': mcp.toJsonList()});
      } else if (path == '/api/mcp/save' && method == 'POST') {
        final Map<String, dynamic> body = await _readBody(req);
        final Object? rawList = body['servers'];
        if (rawList is! List) {
          res.statusCode = 400;
          _json(res, <String, dynamic>{'error': 'servers 必须是数组'});
          return;
        }
        final List<McpServerConfig> configs = <McpServerConfig>[];
        for (final Object? raw in rawList) {
          final McpServerConfig? cfg = McpServerConfig.fromJson(raw);
          if (cfg != null) configs.add(cfg);
        }
        final McpConfigStore store =
            mcpStore ?? McpConfigStore('${dataDir ?? '.'}/mcp.json', logger: logger);
        mcpStore = store;
        await store.save(configs);
        await mcp.load(configs, registry: toolRegistry);
        _json(res, <String, dynamic>{'ok': true, 'servers': mcp.toJsonList()});
      } else if (path == '/api/toolchain' && method == 'GET') {
        final Toolchain tc = Toolchain.active;
        final List<ToolStatus> tools = await tc.probe();
        _json(res, <String, dynamic>{
          'tools': tools.map((ToolStatus t) => t.toJson()).toList(growable: false),
          'package_manager': tc.packageManager,
          'bin_dir': tc.binDir,
          'extra_paths': Toolchain.readExtraPaths(dataDir),
          'path': tc.pathValue,
          'installed': EnvRecord(dataDir ?? '').toJsonList(binDir: tc.binDir),
        });
      } else if (path == '/api/toolchain/record/remove' && method == 'POST') {
        final Map<String, dynamic> data = await _readBody(req);
        final Object? raw = data['names'];
        final List<String> names = (raw is List)
            ? raw.map((Object? e) => e.toString()).toList(growable: false)
            : <String>[];
        final EnvRecord rec = EnvRecord(dataDir ?? '');
        await rec.remove(names);
        _json(res, <String, dynamic>{
          'ok': true,
          'installed': rec.toJsonList(binDir: Toolchain.active.binDir),
        });
      } else if (path == '/api/toolchain/save' && method == 'POST') {
        final Map<String, dynamic> data = await _readBody(req);
        final Object? raw = data['extra_paths'];
        final List<String> paths = (raw is List)
            ? raw.map((Object? e) => e.toString()).toList(growable: false)
            : const <String>[];
        final Toolchain tc = Toolchain.configure(
            dataDir: dataDir, extraPaths: paths);
        await tc.saveExtraPaths(paths);
        _json(res, <String, dynamic>{
          'ok': true,
          'extra_paths': Toolchain.readExtraPaths(dataDir),
          'path': tc.pathValue,
        });
      } else if (path == '/api/toolchain/install' && method == 'POST') {
        final Map<String, dynamic> data = await _readBody(req);
        final Object? raw = data['tools'];
        final List<String> names = (raw is List)
            ? raw.map((Object? e) => e.toString()).toList(growable: false)
            : const <String>[];
        final Map<String, dynamic> r = await Toolchain.active.install(names);
        _json(res, r);
      } else if (path == '/api/skills' && method == 'GET') {
        final SkillRegistry? sr = _skills();
        if (sr == null) {
          res.statusCode = 409;
          _json(res, <String, dynamic>{'error': 'no_project'});
          return;
        }
        _json(res, <String, dynamic>{
          'dir': sr.dir,
          'skills': sr.scan().map((Skill s) => s.toJson()).toList(growable: false),
        });
      } else if (path == '/api/skills/save' && method == 'POST') {
        final SkillRegistry? sr = _skills();
        if (sr == null) {
          res.statusCode = 409;
          _json(res, <String, dynamic>{'error': 'no_project'});
          return;
        }
        final Map<String, dynamic> data = await _readBody(req);
        try {
          final Skill saved = await sr.save(
            id: (data['id'] ?? '').toString(),
            name: (data['name'] ?? '').toString(),
            description: (data['description'] ?? '').toString(),
            content: (data['content'] ?? '').toString(),
            enabled: (data['enabled'] as bool?) ?? true,
          );
          _contexts.clear(); // 技能变了，下次派任务重新读
          _json(res, <String, dynamic>{'ok': true, 'skill': saved.toJson()});
        } on ArgumentError catch (e) {
          res.statusCode = 400;
          _json(res, <String, dynamic>{'error': 'invalid', 'message': e.message});
        }
      } else if (path == '/api/skills/delete' && method == 'POST') {
        final SkillRegistry? sr = _skills();
        final Map<String, dynamic> data = await _readBody(req);
        final String id = (data['id'] ?? '').toString();
        final bool ok = sr != null && await sr.delete(id);
        if (ok) _contexts.clear();
        _json(res, <String, dynamic>{'ok': ok});
      } else if (path == '/api/skills/toggle' && method == 'POST') {
        final SkillRegistry? sr = _skills();
        final Map<String, dynamic> data = await _readBody(req);
        final String id = (data['id'] ?? '').toString();
        final bool enabled = (data['enabled'] as bool?) ?? true;
        final Skill? s = sr == null ? null : await sr.setEnabled(id, enabled);
        if (s != null) _contexts.clear();
        _json(res, <String, dynamic>{'ok': s != null, 'skill': s?.toJson()});
      } else if (path == '/api/plan/apply' && method == 'POST') {
        final Map<String, dynamic> data = await _readBody(req);
        final _RequirementJob? job =
            _jobs[(data['job_id'] ?? '').toString()];
        final Workspace? ws = _lastWorkspace;
        if (job == null) {
          res.statusCode = 404;
          _json(res, <String, dynamic>{'error': 'job_not_found'});
          return;
        }
        if (ws == null || job.pendingEdits.isEmpty) {
          res.statusCode = 400;
          _json(res, <String, dynamic>{'error': 'no_pending_edits'});
          return;
        }
        final List<Map<String, dynamic>> applied = <Map<String, dynamic>>[];
        for (final Map<String, dynamic> e in job.pendingEdits) {
          final String p = (e['path'] ?? '').toString();
          final String content = (e['content'] ?? '').toString();
          if (p.isEmpty) continue;
          await ws.writeFile(p, content,
              reason: 'plan-apply', confirmed: true);
          applied.add(<String, dynamic>{
            'path': p,
            'created': e['created'] == true,
          });
        }
        job.appliedPaths = applied;
        job.applied = true;
        job.pendingEdits = <Map<String, dynamic>>[];
        logger.info('plan', '已应用 ${applied.length} 个文件');
        _json(res, <String, dynamic>{'ok': true, 'applied': applied});
      } else if (path == '/api/plan/discard' && method == 'POST') {
        final Map<String, dynamic> data = await _readBody(req);
        final _RequirementJob? job =
            _jobs[(data['job_id'] ?? '').toString()];
        if (job == null) {
          res.statusCode = 404;
          _json(res, <String, dynamic>{'error': 'job_not_found'});
          return;
        }
        job.pendingEdits = <Map<String, dynamic>>[];
        job.applied = false;
        _json(res, <String, dynamic>{'ok': true});
      } else if (path == '/api/plan/rollback' && method == 'POST') {
        final Map<String, dynamic> data = await _readBody(req);
        final _RequirementJob? job =
            _jobs[(data['job_id'] ?? '').toString()];
        final Workspace? ws = _lastWorkspace;
        if (job == null || ws == null) {
          res.statusCode = 404;
          _json(res, <String, dynamic>{'error': 'job_not_found'});
          return;
        }
        final List<String> restored = <String>[];
        for (final Map<String, dynamic> e in job.appliedPaths) {
          final String p = (e['path'] ?? '').toString();
          if (p.isEmpty) continue;
          if (e['created'] == true) {
            try {
              ws.repo.delete(p, confirmed: true);
            } catch (_) {}
          } else {
            ws.versions.undo(p);
          }
          restored.add(p);
        }
        job.appliedPaths = <Map<String, dynamic>>[];
        job.applied = false;
        logger.info('plan', '已撤销 ${restored.length} 个文件');
        _json(res, <String, dynamic>{'ok': true, 'restored': restored});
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
      if (forwarded != null && forwarded.isNotEmpty)
        return forwarded.split(',').first.trim();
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
      final String session = auth.login(token, clientId: _clientIp(req));
      final String secure = config.https ? '; Secure' : '';
      res.headers.add('Set-Cookie',
          'forgeai_session=$session; HttpOnly; SameSite=Strict; Path=/$secure; Max-Age=${auth.sessionTtl.inSeconds}');
      _json(res, <String, dynamic>{'ok': true});
    } on AuthException catch (e) {
      res.statusCode = e.code == 'rate_limited'
          ? 429
          : (e.code == 'too_many_attempts' || e.code == 'locked' ? 429 : 401);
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
    final Project? project = _projectFor(id);
    if (project == null) return null;
    return FileRepository(project: project, policy: filePolicy, logger: logger);
  }

  Project? _projectFor(String? id) {
    if (id == null || id.isEmpty) return projects.active;
    for (final Project p in projects.all) {
      if (p.id == id) return p;
    }
    return null;
  }

  Future<Map<String, dynamic>> _readBody(HttpRequest req) async {
    final String body = await utf8.decoder.bind(req).join();
    try {
      return jsonDecode(body) as Map<String, dynamic>;
    } catch (_) {
      return <String, dynamic>{};
    }
  }

  /// 二进制资源出口：图片、HTML、PDF 等直接回原始字节。
  ///
  /// 网页端把回复里的 `![x](相对路径)` 改写成本接口地址；
  /// HTML 走 CSP sandbox，脚本能跑但拿不到同源 cookie / DOM。
  /// 用户从聊天框粘贴/上传的图片：落到项目里，模型需要时用 img.view 看。
  Future<void> _handleAttachmentUpload(
      HttpRequest req, HttpResponse res) async {
    final Workspace? ws = _lastWorkspace;
    if (ws == null) {
      res.statusCode = 503;
      _json(res, <String, dynamic>{'error': 'workspace_unavailable'});
      return;
    }
    final Map<String, dynamic> data = await _readBody(req);
    final String rawName = (data['name'] ?? 'image.png').toString();
    final String b64 = (data['data_base64'] ?? '').toString();
    if (b64.isEmpty) {
      res.statusCode = 400;
      _json(res, <String, dynamic>{'error': 'empty_data'});
      return;
    }
    List<int> bytes;
    try {
      bytes = base64Decode(b64.contains(',') ? b64.split(',').last : b64);
    } catch (_) {
      res.statusCode = 400;
      _json(res, <String, dynamic>{'error': 'bad_base64'});
      return;
    }
    if (bytes.length > kMaxViewImageBytes) {
      res.statusCode = 413;
      _json(res, <String, dynamic>{
        'error': 'too_large',
        'message': '图片超过 8MB，先压一下再发',
      });
      return;
    }
    final String? mime = sniffImageMime(bytes);
    if (mime == null) {
      res.statusCode = 415;
      _json(res, <String, dynamic>{
        'error': 'unsupported_type',
        'message': '只支持 png / jpg / webp / gif',
      });
      return;
    }
    final String ext = mime.split('/').last.replaceAll('jpeg', 'jpg');
    final String safe = rawName
        .replaceAll(RegExp(r'\.(png|jpe?g|webp|gif)$', caseSensitive: false), '')
        .replaceAll(RegExp(r'[^\w.\-\u4e00-\u9fa5]'), '_')
        .replaceAll(RegExp(r'_+'), '_');
    final String stamp = DateTime.now()
        .toIso8601String()
        .replaceAll(RegExp(r'[:.]'), '-')
        .substring(0, 19);
    final String rel = '.forgeai/uploads/$stamp-$safe.$ext';
    try {
      final File f = File(ws.repo.resolve(rel));
      f.parent.createSync(recursive: true);
      f.writeAsBytesSync(bytes, flush: true);
    } catch (e) {
      res.statusCode = 500;
      _json(res, <String, dynamic>{
        'error': 'write_failed',
        'message': Logger.redact(e.toString()),
      });
      return;
    }
    _json(res, <String, dynamic>{
      'ok': true,
      'path': rel,
      'bytes': bytes.length,
      'mime': mime,
    });
  }

  Future<void> _handleBlob(HttpRequest req, HttpResponse res) async {
    final Map<String, dynamic> data = <String, dynamic>{};
    req.uri.queryParameters.forEach((String k, String v) => data[k] = v);
    final FileRepository? repo = _repoFor(data);
    if (repo == null) {
      res.statusCode = 400;
      _json(res, <String, dynamic>{'error': 'no_project'});
      return;
    }
    final String path = (data['path'] as String?) ?? '';
    if (path.isEmpty) {
      res.statusCode = 400;
      _json(res, <String, dynamic>{'error': 'invalid_argument', 'message': '缺少 path'});
      return;
    }
    final File file;
    try {
      file = File(repo.resolve(path));
    } on FileAccessException catch (e) {
      res.statusCode = 403;
      _json(res, <String, dynamic>{'error': 'forbidden', 'message': e.message});
      return;
    }
    if (!file.existsSync() || file is Directory) {
      res.statusCode = 404;
      _json(res, <String, dynamic>{'error': 'not_found', 'path': path});
      return;
    }
    final String ext = path.contains('.')
        ? path.split('.').last.toLowerCase()
        : '';
    const Map<String, String> types = <String, String>{
      'png': 'image/png',
      'jpg': 'image/jpeg',
      'jpeg': 'image/jpeg',
      'gif': 'image/gif',
      'webp': 'image/webp',
      'svg': 'image/svg+xml',
      'ico': 'image/x-icon',
      'html': 'text/html; charset=utf-8',
      'htm': 'text/html; charset=utf-8',
      'css': 'text/css; charset=utf-8',
      'js': 'text/javascript; charset=utf-8',
      'json': 'application/json; charset=utf-8',
      'pdf': 'application/pdf',
      'mp4': 'video/mp4',
      'webm': 'video/webm',
      'woff2': 'font/woff2',
      'ttf': 'font/ttf',
      'txt': 'text/plain; charset=utf-8',
      'md': 'text/plain; charset=utf-8',
    };
    final bool isHtml = ext == 'html' || ext == 'htm';
    res.headers.set('Content-Type', types[ext] ?? 'application/octet-stream');
    res.headers.set('X-Content-Type-Options', 'nosniff');
    res.headers.set('Cache-Control', 'no-store');
    // 允许被工作台同源 iframe 内嵌（默认响应头是 DENY）。
    res.headers.set('X-Frame-Options', 'SAMEORIGIN');
    if (isHtml) {
      // HTML 预览：允许脚本与表单，但用 opaque origin 隔离，读不到宿主的登录态。
      res.headers.set('Content-Security-Policy',
          "sandbox allow-scripts allow-forms allow-popups allow-modals allow-orientation-lock; frame-ancestors 'self'");
    } else {
      res.headers.set('Content-Security-Policy', "frame-ancestors 'self'");
    }
    if (data['download'] == '1') {
      final String name = path.split(RegExp(r'[\\/]')).last;
      res.headers.set('Content-Disposition', 'attachment; filename="$name"');
    }
    try {
      await res.addStream(file.openRead());
    } catch (e) {
      logger.warn('files', '读取 $path 失败: ${Logger.redact(e.toString())}');
    }
    await res.close();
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
      _json(res,
          <String, dynamic>{'error': 'no_project', 'message': '请先创建或打开项目'});
      return;
    }
    final String path = (data['path'] as String?) ?? '';
    try {
      switch (op) {
        case 'list':
          final String dir = (data['path'] as String?) ?? '';
          final List<Map<String, dynamic>> items =
              repo.list(dir).map((FileSystemEntity e) {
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
            _json(res, <String, dynamic>{
              'error': 'invalid_argument',
              'message': '缺少 path'
            });
            return;
          }
          _json(res, <String, dynamic>{
            'ok': true,
            'path': path,
            'content': repo.read(path)
          });
          return;

        case 'create':
          if (path.isEmpty) {
            res.statusCode = 400;
            _json(res, <String, dynamic>{
              'error': 'invalid_argument',
              'message': '缺少 path'
            });
            return;
          }
          repo.create(path, content: (data['content'] as String?) ?? '');
          _json(res,
              <String, dynamic>{'ok': true, 'path': path, 'created': true});
          return;

        case 'write':
          if (path.isEmpty) {
            res.statusCode = 400;
            _json(res, <String, dynamic>{
              'error': 'invalid_argument',
              'message': '缺少 path'
            });
            return;
          }
          final bool exists = File(repo.resolve(path)).existsSync();
          if (exists && (data['confirmed'] as bool?) != true) {
            // 覆盖已有文件：生成确认令牌，要求二次确认。
            final String token = _newConfirmToken();
            _pendingOps[token] = _PendingFileOp(
                op: 'write',
                projectId: repo.project.id,
                path: path,
                content: (data['content'] as String?) ?? '',
                createdAt: DateTime.now());
            res.statusCode = 409;
            _json(res, <String, dynamic>{
              'error': 'confirmation_required',
              'confirm_token': token,
              'message': '文件已存在，覆盖需确认',
            });
            return;
          }
          // 修改前生成版本快照，支持撤销/回退。
          workspaceFor(repo.project)
              .versions
              .snapshot(path, reason: 'before-web-edit');
          repo.write(path, (data['content'] as String?) ?? '',
              confirmed: exists);
          _json(res,
              <String, dynamic>{'ok': true, 'path': path, 'written': true});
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
            _pendingOps[token] = _PendingFileOp(
                op: 'delete',
                projectId: repo.project.id,
                path: path,
                createdAt: DateTime.now());
            res.statusCode = 409;
            _json(res, <String, dynamic>{
              'error': 'confirmation_required',
              'confirm_token': token,
              'message': '删除操作不可逆，需确认',
            });
            return;
          }
          repo.delete(path, confirmed: true);
          _json(res,
              <String, dynamic>{'ok': true, 'path': path, 'deleted': true});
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
      _json(res, <String, dynamic>{
        'error': 'file_access_denied',
        'message': e.message
      });
      return;
    }
    res.statusCode = 400;
    _json(res, <String, dynamic>{'error': 'unknown_op', 'op': op});
  }

  Future<void> _confirmFileOp(HttpRequest req, HttpResponse res) async {
    final Map<String, dynamic> data = await _readBody(req);
    final String token = (data['confirm_token'] as String?) ?? '';
    final _PendingFileOp? pending = _pendingOps.remove(token);
    if (pending == null ||
        DateTime.now().difference(pending.createdAt) > _pendingOpTtl) {
      res.statusCode = 400;
      _json(res,
          <String, dynamic>{'error': 'invalid_token', 'message': '确认令牌无效或已过期'});
      return;
    }
    final Project? project = _projectFor(pending.projectId);
    if (project == null) {
      res.statusCode = 400;
      _json(res, <String, dynamic>{'error': 'no_project'});
      return;
    }
    final FileRepository repo =
        FileRepository(project: project, policy: filePolicy, logger: logger);
    try {
      if (pending.op == 'write') {
        workspaceFor(project)
            .versions
            .snapshot(pending.path, reason: 'before-confirmed-edit');
        repo.write(pending.path, pending.content ?? '', confirmed: true);
      } else if (pending.op == 'delete') {
        workspaceFor(project)
            .versions
            .snapshot(pending.path, reason: 'before-delete');
        repo.delete(pending.path, confirmed: true);
      }
      _json(res, <String, dynamic>{
        'ok': true,
        'op': pending.op,
        'path': pending.path
      });
    } on FileAccessException catch (e) {
      res.statusCode = 400;
      _json(res, <String, dynamic>{
        'error': 'file_access_denied',
        'message': e.message
      });
    }
  }

  String _newConfirmToken() {
    // 清理过期/超量的待确认操作，防止重放与内存无限增长。
    final DateTime now = DateTime.now();
    _pendingOps.removeWhere((String _, _PendingFileOp op) =>
        now.difference(op.createdAt) > _pendingOpTtl);
    while (_pendingOps.length >= _maxPendingOps) {
      _pendingOps.remove(_pendingOps.keys.first);
    }
    final List<int> bytes =
        List<int>.generate(24, (_) => _secureRandom.nextInt(256));
    return 'cf-${base64Url.encode(bytes).replaceAll('=', '')}';
  }

  /// 返回相对项目根的路径，避免把宿主绝对路径暴露给网页端。
  String pathOfProject(Project project, String absPath) =>
      _hideProjectRoot(project, absPath);

  /// 把文本中出现的宿主绝对路径替换为项目相对路径（用于 search 的 "path:line: text"）。
  String _hideProjectRoot(Project project, String text) {
    final String root = project.rootPath.replaceAll('\\', '/');
    return text.replaceAll('$root/', '');
  }

  // ─────────────────────────── 模型 / 构建 / 版本 / 插件 API ───────────────────────────

  /// 配置模型：API Key 加密落盘，配置本身只保存 key 引用，不含明文。
  Future<void> _configureModel(HttpRequest req, HttpResponse res) async {
    final Map<String, dynamic> data = await _readBody(req);
    final String id = (data['id'] as String?) ?? 'default';
    final String baseUrl = (data['base_url'] as String?) ?? '';
    final String modelId = (data['model_id'] as String?) ?? '';
    final String apiKey = (data['api_key'] as String?) ?? '';
    if (baseUrl.isEmpty || modelId.isEmpty) {
      res.statusCode = 400;
      _json(res, <String, dynamic>{
        'error': 'invalid_argument',
        'message': '缺少 base_url 或 model_id'
      });
      return;
    }
    final String keyRef = 'model/$id/key';
    if (apiKey.isNotEmpty) {
      // 仅写入加密密文，Key 明文绝不进入配置或日志。
      await secrets.setEncrypted(keyRef, apiKey);
    }
    final ModelConfig? existing = models.get(id);
    final bool auto = data['context_window_auto'] is bool
        ? data['context_window_auto'] as bool
        : (existing?.contextWindowAuto ?? true);
    final int ctxWindow = (data['context_window'] as num?)?.toInt() ??
        existing?.contextWindow ??
        ModelContextCatalog.defaultContextWindow;
    final double ratio = (data['context_compress_ratio'] as num?)?.toDouble() ??
        existing?.contextCompressRatio ??
        0.75;
    final ModelConfig cfg = ModelConfig(
      id: id,
      name: (data['name'] as String?) ?? id,
      baseUrl: baseUrl,
      apiKeyRef: keyRef,
      modelId: modelId,
      temperature: (data['temperature'] as num?)?.toDouble() ?? 0.2,
      maxTokens: (data['max_tokens'] as num?)?.toInt() ?? 8192,
      timeout:
          Duration(seconds: (data['timeout_seconds'] as num?)?.toInt() ?? 60),
      maxRetries: (data['max_retries'] as num?)?.toInt() ?? 2,
      contextWindow: ctxWindow,
      contextWindowAuto: auto,
      contextCompressRatio: ratio,
      thinkingLevel: (data['thinking_level'] as String?) ??
          existing?.thinkingLevel ??
          'default',
      thinkingBudget: (data['thinking_budget'] as num?)?.toInt() ??
          existing?.thinkingBudget ??
          0,
      availableModels: _stringList(data['available_models']) ??
          existing?.availableModels ??
          const <String>[],
      reasoningEfforts: _stringList(data['reasoning_efforts']) ??
          existing?.reasoningEfforts ??
          const <String>[],
    );
    models.register(cfg);
    // 新模型（或还没有档位信息）时自动探测上游 /models 的可用模型与思考档位。
    ModelConfig effective = cfg;
    bool discovered = false;
    if (cfg.reasoningEfforts.isEmpty || cfg.availableModels.isEmpty) {
      try {
        final List<RemoteModelInfo> remote =
            await models.modelClient.fetchModelCapabilities(cfg);
        if (remote.isNotEmpty) {
          final RemoteModelInfo? cur = remote
              .where((RemoteModelInfo m) => m.id == cfg.modelId)
              .cast<RemoteModelInfo?>()
              .firstWhere((RemoteModelInfo? m) => m != null,
                  orElse: () => null);
          List<String> efforts = cur?.reasoningEfforts ?? cfg.reasoningEfforts;
          // 上游 /models 只回 id 是常态（多数代理如此），这时实测一次，
          // 省得用户以为"探测不出来"只能自己瞎填档位。
          if (efforts.isEmpty) {
            final EffortProbeResult probe =
                await models.modelClient.probeReasoningEfforts(cfg);
            if (probe.efforts.isNotEmpty) efforts = probe.efforts;
            logger.info('model', 'probe efforts=${probe.efforts} (${probe.verdict})');
          }
          effective = cfg.copyWith(
            availableModels: remote.map((RemoteModelInfo m) => m.id).toList(),
            reasoningEfforts: efforts,
          );
          models.register(effective);
          discovered = true;
        }
      } catch (_) {
        // 上游不可达或不支持 /models 时保持原配置，不阻塞保存。
      }
    }
    _applyModelsToAgents();
    onModelsChanged?.call();
    _json(res, <String, dynamic>{
      'ok': true,
      'model': effective.toJson(),
      'capabilities_discovered': discovered,
      'key_saved_encrypted': apiKey.isNotEmpty,
    });
  }

  /// 连接测试：用刚配置的模型请求 /models。
  Future<void> _testModel(HttpRequest req, HttpResponse res) async {
    final Map<String, dynamic> data = await _readBody(req);
    final String id = (data['id'] as String?) ?? 'default';
    final ModelConfig? cfg = models.get(id);
    if (cfg == null) {
      res.statusCode = 404;
      _json(res, <String, dynamic>{'error': 'model_not_found'});
      return;
    }
    try {
      final List<String> list = await models.modelClient.fetchModels(cfg);
      _json(res, <String, dynamic>{'ok': true, 'models': list});
    } catch (e) {
      res.statusCode = 502;
      _json(res, <String, dynamic>{
        'error': 'model_unreachable',
        'message': Logger.redact(e.toString())
      });
    }
  }

  Future<void> _discoverModels(HttpRequest req, HttpResponse res) async {
    final Map<String, dynamic> data = await _readBody(req);
    final String id = (data['id'] as String?) ?? 'default';
    ModelConfig? cfg = models.get(id);
    final String baseUrl = (data['base_url'] as String?) ?? cfg?.baseUrl ?? '';
    final String modelId = (data['model_id'] as String?) ?? cfg?.modelId ?? '';
    final String apiKey = (data['api_key'] as String?) ?? '';
    if (baseUrl.isEmpty) {
      res.statusCode = 400;
      _json(res, <String, dynamic>{'ok': false, 'message': '缺少 Base URL'});
      return;
    }
    String keyRef = cfg?.apiKeyRef ?? 'model/$id/key';
    if (apiKey.isNotEmpty) {
      keyRef = 'model/discover/key';
      await secrets.setEncrypted(keyRef, apiKey);
    }
    cfg ??= ModelConfig(
      id: id,
      name: id,
      baseUrl: baseUrl,
      apiKeyRef: keyRef,
      modelId: modelId.isEmpty ? 'discover' : modelId,
    );
    if (apiKey.isNotEmpty || baseUrl != cfg.baseUrl) {
      cfg = cfg.copyWith(baseUrl: baseUrl, apiKeyRef: keyRef);
    }
    try {
      final List<RemoteModelInfo> remote =
          await models.modelClient.fetchModelCapabilities(cfg);
      final String selected = modelId.isEmpty ? cfg.modelId : modelId;
      final RemoteModelInfo? current = remote
          .where((RemoteModelInfo m) => m.id == selected)
          .cast<RemoteModelInfo?>()
          .firstWhere((RemoteModelInfo? m) => m != null, orElse: () => null);
      List<String> efforts = current?.reasoningEfforts ?? const <String>[];
      Map<String, dynamic>? probe;
      // 上游没在 /models 里声明档位时就实测一次：很多代理只回 id，
      // 但请求里其实是校验 reasoning_effort 的。
      if (efforts.isEmpty && current != null) {
        final EffortProbeResult p =
            await models.modelClient.probeReasoningEfforts(cfg);
        efforts = p.efforts;
        probe = p.toJson();
      }
      _json(res, <String, dynamic>{
        'ok': true,
        'models': remote.map((RemoteModelInfo m) => m.toJson()).toList(),
        'available_models': remote.map((RemoteModelInfo m) => m.id).toList(),
        'reasoning_efforts': efforts,
        if (probe != null) 'probe': probe,
      });
    } catch (e) {
      res.statusCode = 502;
      _json(res, <String, dynamic>{
        'ok': false,
        'message': Logger.redact(e.toString()),
      });
    }
  }

  static List<String>? _stringList(Object? raw) {
    if (raw is! List) return null;
    return raw
        .map((Object? e) => e?.toString().trim() ?? '')
        .where((String s) => s.isNotEmpty)
        .toSet()
        .toList();
  }

  /// 把已配置的模型指派给主控与编码子 Agent。
  void _applyModelsToAgents() {
    if (models.all.isEmpty) return;
    final String id = models.all.first.id;
    // MasterAgent.modelConfigId 是 final，无法运行时改；主控拆计划用第一个模型，
    // 通过替换其 models 引用中的默认配置实现。详见 serve.dart 装配时注入。
    for (final SubAgent a in master?.subAgents ?? <SubAgent>[]) {
      // 子 Agent 的 modelConfigId 同样为 final；在 serve.dart 启动时以 'default' 装配，
      // 这里配置 id 使用 'default' 即可自动生效。
      if (a.id == 'sub-code' && a.modelConfigId == id) {
        logger.info('model', 'code agent bound to $id');
      }
    }
  }

  /// 构建运行（Docker / 原生），统一返回 stdout/stderr/退出码/状态。
  Future<void> _handleBuild(HttpRequest req, HttpResponse res) async {
    final Map<String, dynamic> data = await _readBody(req);
    final String mode = (data['mode'] as String?) ?? 'native';
    final String command = (data['command'] as String?) ?? '';
    final String workDir = (data['working_directory'] as String?) ?? '';
    if (command.isEmpty) {
      res.statusCode = 400;
      _json(res, <String, dynamic>{
        'error': 'invalid_argument',
        'message': '缺少 command'
      });
      return;
    }
    final BuildEnvironment env;
    if (mode == 'docker') {
      final Project? p = projects.active;
      if (p == null) {
        res.statusCode = 400;
        _json(res, <String, dynamic>{'error': 'no_project'});
        return;
      }
      env = DockerEnvironment(
        image: (data['image'] as String?) ?? 'dart:stable',
        containerName: (data['container'] as String?) ?? 'forgeai-build',
        projectMount: p.rootPath,
      );
    } else {
      env = NativeEnvironment();
    }
    try {
      final BuildResult result = await env.run(command,
          workingDirectory: workDir.isEmpty ? null : workDir);
      _json(res, <String, dynamic>{'ok': true, 'result': result.toJson()});
    } catch (e) {
      res.statusCode = 500;
      _json(res, <String, dynamic>{
        'error': 'build_failed',
        'message': Logger.redact(e.toString())
      });
    }
  }

  Future<void> _handleDiff(HttpRequest req, HttpResponse res) async {
    final Map<String, dynamic> data = await _readBody(req);
    final Project? project = _projectFor(data['project_id'] as String?);
    if (project == null) {
      res.statusCode = 400;
      _json(res, <String, dynamic>{'error': 'no_project'});
      return;
    }
    final String before = (data['before'] as String?) ?? '';
    final String after = (data['after'] as String?) ?? '';
    final Workspace ws = workspaceFor(project);
    _json(
        res, <String, dynamic>{'ok': true, 'diff': ws.diffText(before, after)});
  }

  Future<void> _handleVersion(
      HttpRequest req, HttpResponse res, String op) async {
    final Map<String, dynamic> data = await _readBody(req);
    req.uri.queryParameters.forEach((String k, String v) => data[k] = v);
    final FileRepository? repo = _repoFor(data);
    if (repo == null) {
      res.statusCode = 400;
      _json(res, <String, dynamic>{'error': 'no_project'});
      return;
    }
    final String path = (data['path'] as String?) ?? '';
    final Project project = repo.project;
    final Workspace ws = workspaceFor(project);
    if (op == 'history') {
      _json(res, <String, dynamic>{'ok': true, 'versions': ws.history(path)});
      return;
    }
    if (path.isEmpty) {
      res.statusCode = 400;
      _json(res, <String, dynamic>{'error': 'invalid_argument'});
      return;
    }
    final String? content = op == 'undo'
        ? ws.undo(path)
        : ws.rollback(path, (data['index'] as num?)?.toInt() ?? 0);
    if (content == null) {
      res.statusCode = 404;
      _json(res, <String, dynamic>{'error': 'no_version'});
      return;
    }
    _json(res, <String, dynamic>{'ok': true, 'path': path, 'restored': true});
  }

  Future<void> _installPlugin(HttpRequest req, HttpResponse res) async {
    final Map<String, dynamic> data = await _readBody(req);
    final String manifestJson = (data['manifest_json'] as String?) ?? '';
    if (manifestJson.isEmpty) {
      res.statusCode = 400;
      _json(res, <String, dynamic>{
        'error': 'invalid_argument',
        'message': '缺少 manifest_json'
      });
      return;
    }
    try {
      final PluginState state = pluginManager.install(manifestJson);
      _json(res, <String, dynamic>{
        'ok': true,
        'id': state.manifest.id,
        'phase': state.phase.name,
        'declared_permissions': state.manifest.permissions
            .map((Permission p) => p.wireName)
            .toList(),
      });
    } catch (e) {
      res.statusCode = 400;
      _json(res, <String, dynamic>{
        'error': 'manifest_invalid',
        'message': e.toString()
      });
    }
  }

  Future<void> _loadPlugin(HttpRequest req, HttpResponse res) async {
    final Map<String, dynamic> data = await _readBody(req);
    final String id = (data['id'] as String?) ?? '';
    final String entry = (data['entry'] as String?) ?? '';
    if (id.isEmpty || entry.isEmpty) {
      res.statusCode = 400;
      _json(res, <String, dynamic>{
        'error': 'invalid_argument',
        'message': '缺少 id 或 entry'
      });
      return;
    }
    final PluginLoadResult result = await pluginRunner.load(id, entry);
    if (result.ok) {
      final PluginSession? session = pluginRunner.session(id);
      session?.notifications.listen((PluginNotificationLike n) {
        final Map<String, dynamic> json = n.toJson();
        json['at'] = DateTime.now().toIso8601String();
        _pluginNotifications.add(json);
        if (_pluginNotifications.length > 200) _pluginNotifications.removeAt(0);
        logger.info('plugin:$id', 'notify ${n.method}');
      });
    } else {
      res.statusCode = 500;
    }
    _json(res, result.toJson());
  }

  /// 单任务控制：pause / resume / cancel / retry / rerun。
  /// body: { action, id, run? } —— run=true 时 resume/retry/rerun 后立即重跑队列。
  Future<void> _handleTaskAction(HttpRequest req, HttpResponse res) async {
    if (master == null) {
      res.statusCode = 503;
      _json(res, <String, dynamic>{'error': 'master_agent_unavailable'});
      return;
    }
    final Map<String, dynamic> data = await _readBody(req);
    final String action = (data['action'] as String?) ?? '';
    final String id = (data['id'] as String?) ?? '';
    final bool run = data['run'] as bool? ?? false;
    if (id.isEmpty) {
      res.statusCode = 400;
      _json(res, <String, dynamic>{'error': 'missing_id'});
      return;
    }
    bool ok = false;
    switch (action) {
      case 'pause':
        ok = master!.queue.pause(id);
        break;
      case 'resume':
        ok = master!.queue.resume(id);
        break;
      case 'cancel':
        ok = master!.queue.cancel(id);
        break;
      case 'retry':
        ok = master!.queue.retry(id);
        break;
      case 'rerun':
        ok = master!.queue.rerun(id);
        break;
      default:
        res.statusCode = 400;
        _json(res,
            <String, dynamic>{'error': 'unknown_action', 'action': action});
        return;
    }
    if (!ok) {
      res.statusCode = 404;
      _json(res, <String, dynamic>{
        'error': 'task_not_actionable',
        'id': id,
        'action': action
      });
      return;
    }
    Map<String, AgentResult>? rerunResults;
    if (run && (action == 'resume' || action == 'retry' || action == 'rerun')) {
      rerunResults = await master!.runQueue();
    }
    final Task? t = master!.queue.get(id);
    _json(res, <String, dynamic>{
      'ok': true,
      'action': action,
      'state': t?.state,
      if (rerunResults != null)
        'results': rerunResults.map((String k, AgentResult v) =>
            MapEntry<String, dynamic>(k, <String, dynamic>{
              'ok': v.ok,
              'state': v.state,
              'error': v.error,
              'applied': v.output['applied'],
            })),
    });
  }

  _RequirementJob? get _activeJob =>
      _activeJobId == null ? null : _jobs[_activeJobId];

  /// 提交需求：立即返回 job_id 并在后台执行（不阻塞 HTTP 请求）。
  /// 若请求带 `sync: true`，则等待执行完成并直接返回完整结果（兼容旧客户端）。
  Future<void> _submitRequirement(HttpRequest req, HttpResponse res) async {
    if (master == null) {
      res.statusCode = 503;
      _json(res, <String, dynamic>{'error': 'master_agent_unavailable'});
      return;
    }
    final Map<String, dynamic> data = await _readBody(req);
    final String requirement = (data['requirement'] as String?) ?? '';
    final String clientHistory =
        (data['history_context'] as String?)?.trim() ?? '';
    final bool planMode = (data['plan_mode'] as bool?) ?? false;
    final bool autoApply = (data['auto_apply'] as bool?) ?? false;
    final bool sync = (data['sync'] as bool?) ?? false;
    final String rawToolMode =
        (data['tool_mode'] as String?)?.trim().toLowerCase() ?? '';
    final String toolMode =
        AgentToolRegistry.toolModes.contains(rawToolMode) ? rawToolMode : 'standard';
    final String? requestedSession = (data['session_id'] as String?)?.trim();
    // 用户附的图片：只给路径，模型想看再 img.view，不硬塞进每一轮。
    final List<String> attachments = <String>[];
    final Object? rawAttachments = data['attachments'];
    if (rawAttachments is List) {
      for (final Object? item in rawAttachments) {
        final String p = (item ?? '').toString().trim();
        if (p.isNotEmpty) attachments.add(p);
      }
    }
    if (requirement.isEmpty && attachments.isEmpty) {
      res.statusCode = 400;
      _json(res, <String, dynamic>{'error': 'empty_requirement'});
      return;
    }
    final String requirementText =
        requirementWithAttachments(requirement, attachments);
    final _RequirementJob? running = _activeJob;
    if (running != null && running.state == 'running') {
      res.statusCode = 409;
      _json(res, <String, dynamic>{
        'error': 'job_in_progress',
        'job_id': running.id,
        'message': '已有需求正在执行，请等待完成或先取消',
      });
      return;
    }

    final DateTime now = DateTime.now();
    final String jobId = 'job-${now.microsecondsSinceEpoch}';
    // 会话持久化：首次提交自动建会话，刷新网页后能恢复对话。
    final Map<String, dynamic> session =
        sessionStore.ensure(requestedSession, title: requirement.isEmpty ? '图片' : requirement);
    final String sessionId = session['id'] as String;
    // 主控 AI 需要拿到本会话中用户发过的全部内容（以及助手回复）；
    // 优先使用客户端传来桌面端完整历史，否则用服务端持久化的会话消息。
    final List<ChatMessage> historyFromClient = <ChatMessage>[];
    final Object? rawClientHistory = data['history'];
    if (rawClientHistory is List) {
      for (final Object? item in rawClientHistory) {
        if (item is! Map) continue;
        final String role = (item['role'] ?? '').toString();
        final String content = (item['content'] ?? '').toString().trim();
        if (content.isEmpty) continue;
        if (role == 'user' || role == 'assistant') {
          historyFromClient.add(ChatMessage(role, content));
        }
      }
    }
    final List<ChatMessage> historyMessages = historyFromClient.isNotEmpty
        ? historyFromClient
        : _historyMessagesFromSession(session['messages']);
    // 会话里存用户原话 + 附件路径：那句"需要看就用 img.view"只是给模型的指令，
    // 不该出现在用户自己的气泡里。
    sessionStore.appendMessage(sessionId, role: 'user', content: requirement,
        extra: attachments.isEmpty
            ? null
            : <String, dynamic>{'attachments': attachments});
    final _RequirementJob job = _RequirementJob(
      id: jobId,
      requirement: requirementText,
      historyContext: clientHistory,
      historyMessages: historyMessages,
      planMode: planMode,
      autoApply: autoApply,
      startedAt: now,
      sessionId: sessionId,
      toolMode: toolMode,
    );
    _jobs[jobId] = job;
    _jobSessions[jobId] = sessionId;
    _activeJobId = jobId;
    sessionStore.setJob(sessionId, jobId,
        snapshot: job.toJson(master!.queue.tasks));
    // 保留最近的任务记录。
    while (_jobs.length > _maxJobs) {
      _jobs.remove(_jobs.keys.first);
    }

    final Future<void> runner = _runJob(job, master!);
    if (!sync) {
      unawaited(runner);
      res.statusCode = 202;
      _json(res, <String, dynamic>{
        'ok': true,
        'job_id': jobId,
        'session_id': sessionId,
        'state': job.state,
      });
      return;
    }
    await runner;
    _json(res, <String, dynamic>{
      ...job.toJson(master!.queue.tasks),
      'session_id': sessionId,
    });
  }

  /// SSE 实时流：把总线上的活动、任务状态推到浏览器。
  ///
  /// 之前网页端是 800ms 轮询，思考与正文都是一跳一跳地冒出来，看着不像流式。
  /// 这里直接推事件，前端收到就增量渲染。
  Future<void> _handleEvents(HttpRequest req, HttpResponse res) async {
    res.statusCode = 200;
    res.headers.set('content-type', 'text/event-stream; charset=utf-8');
    res.headers.set('cache-control', 'no-cache, no-transform');
    res.headers.set('x-accel-buffering', 'no');
    res.bufferOutput = false;

    void send(Map<String, dynamic> data) {
      try {
        res.write('data: ${jsonEncode(data)}\n\n');
      } catch (_) {}
    }

    send(<String, dynamic>{
      'type': 'hello',
      'ts': DateTime.now().toIso8601String(),
    });
    try {
      await res.flush();
    } catch (_) {}

    final StreamSubscription<AgentMessage> sub =
        bus.subscribe('all').listen((AgentMessage m) {
      if (m.type == MessageType.status) {
        final Object? act = m.payload['activity'];
        if (act is! Map) return;
        send(<String, dynamic>{
          'type': 'activity',
          'task_id': m.taskId,
          'agent_id': m.agentId,
          'activity': <String, dynamic>{
            ...Map<String, dynamic>.from(act),
            'task_id': m.taskId,
            'agent_id': m.agentId,
          },
          'job_id': _activeJobId,
        });
      } else if (m.type == MessageType.result) {
        send(<String, dynamic>{
          'type': 'task',
          'task_id': m.taskId,
          'state': m.state,
          'job_id': _activeJobId,
        });
      }
    });
    final Timer heartbeat = Timer.periodic(const Duration(seconds: 15), (_) {
      try {
        res.write(': ping\n\n');
      } catch (_) {}
    });
    try {
      await res.done;
    } catch (_) {}
    heartbeat.cancel();
    await sub.cancel();
  }

  Future<void> _runJob(_RequirementJob job, MasterAgent master) async {
    // 等 MCP 工具就绪（最多 8 秒），否则首批任务会看不到这些工具。
    final Completer<void>? ready = _mcpReady;
    if (ready != null && !ready.isCompleted) {
      await ready.future.timeout(const Duration(seconds: 8),
          onTimeout: () {});
    }
    master.usageTotals = TokenUsage.zero;
    // 计划模式：只算 diff 不落盘，改动挂起等用户确认。
    final Workspace? planWs = job.planMode ? _lastWorkspace : null;
    if (planWs != null) {
      planWs.beginPlan();
      logger.info('plan', '计划模式：本次只出 diff，不落盘');
    }
    // 实时收集子 Agent 的思考、工具调用与执行结果，供网页端展示。
    final StreamSubscription<AgentMessage> activitySub =
        bus.subscribe('all').listen((AgentMessage m) {
      if (m.type != MessageType.status) return;
      final Object? act = m.payload['activity'];
      if (act is! Map) return;
      final Map<String, dynamic> item = Map<String, dynamic>.from(act);
      item['task_id'] = m.taskId;
      item['agent_id'] = m.agentId;
      item['at'] = m.timestamp.toIso8601String();
      mergeActivity(job.activities, item);
      if (job.activities.length > 400) {
        job.activities.removeRange(0, job.activities.length - 400);
      }
    });
    try {
      final Set<String> existing =
          master.queue.tasks.map((Task t) => t.id).toSet();
      // 档位在跑之前落到注册表上，子 Agent 拿到的工具与提示词随之变化。
      master.toolRegistry?.toolMode = job.toolMode;
      // 值守判定要看用户原话（“直到完成”会强制盯到底，“不用巡检”会强制不盯）。
      master.currentRequirement = job.requirement;
      final bool direct = job.toolMode == 'minimal' ||
          MasterAgent.looksTrivial(job.requirement);
      final Plan plan = direct
          ? master.enqueuePlan(Plan(<PlanItem>[
              PlanItem(
                title: job.toolMode == 'minimal' ? '精简模式执行' : '直接执行',
                description: job.requirement,
                role: 'code',
              ),
            ]))
          : await master.makePlan(
              job.requirement,
              historyContext: job.historyContext,
              history: job.historyMessages,
            );
      // 单任务时把真实会话交给执行者，别让它隔着一层计划猜。
      if (plan.tasks.length == 1 && job.historyMessages.isNotEmpty) {
        for (final SubAgent a in master.subAgents) {
          if (a.role == 'code' || master.subAgents.length == 1) {
            a.contextHistory = List<ChatMessage>.of(job.historyMessages);
            break;
          }
        }
      }
      job.taskIds = master.queue.tasks
          .map((Task t) => t.id)
          .where((String id) => !existing.contains(id))
          .toSet();
      job.plan = plan;
      final Map<String, AgentResult> results = await master.runQueue();
      job.results = results;
      if (job.state != 'cancelled') {
        final bool allCancelled = results.isNotEmpty &&
            results.values.every((AgentResult r) => r.state == 'cancelled');
        job.state = allCancelled ? 'cancelled' : 'done';
      }
    } catch (e) {
      if (job.state != 'cancelled') {
        job.state = 'failed';
        job.error = Logger.redact(e.toString());
      }
    } finally {
      if (planWs != null) {
        job.pendingEdits = planWs.endPlan();
        // 自动确认模式：计划跑完直接把 diff 落盘，仍记 appliedPaths 供「撤销本次」。
        if (job.autoApply && job.pendingEdits.isNotEmpty) {
          final List<Map<String, dynamic>> applied = <Map<String, dynamic>>[];
          for (final Map<String, dynamic> e in job.pendingEdits) {
            final String path = (e['path'] ?? '').toString();
            if (path.isEmpty) continue;
            try {
              await planWs.writeFile(path, (e['content'] ?? '').toString(),
                  reason: 'plan-auto-apply', confirmed: true);
              applied.add(<String, dynamic>{'path': path, 'created': e['created'] == true});
            } catch (err) {
              logger.warn('plan', '自动应用失败 $path: $err');
            }
          }
          job.appliedPaths = applied;
          job.applied = applied.isNotEmpty;
          job.pendingEdits = <Map<String, dynamic>>[];
          logger.info('plan', '自动应用 ${applied.length} 个文件');
        }
      }
      // 总线是异步广播：最后几条活动（用量、收尾消息）可能还在派发队列里，
      // 先让它们落地再退订，否则"跑完刷新看不到最后一条"。
      await Future<void>.delayed(const Duration(milliseconds: 120));
      await activitySub.cancel();
      job.usage = master.usageTotals;
      job.finishedAt = DateTime.now();
      if (_activeJobId == job.id) _activeJobId = null;
      // 任务结束后保存动态子 Agent 的最新上下文与总结。
      _saveAgents();
      // 同时写入会话快照与助手回复，刷新页面/重启服务后仍可恢复。
      final String? sid = job.sessionId ?? _jobSessions[job.id];
      if (sid != null) {
        final Map<String, dynamic> snapshot = job.toJson(master.queue.tasks);
        sessionStore.appendMessage(
          sid,
          role: 'assistant',
          content: _jobReplyText(job),
          extra: <String, dynamic>{
            'job_id': job.id,
            'job_state': job.state,
            'changes': _jobChanges(job),
            // 子 Agent 的思考/工具/结果一起存进消息，刷新或换设备后仍能回看。
            'activities': _compactActivities(job.activities),
            'usage': job.usage.toJson(),
          },
        );
        sessionStore.setJob(sid, job.id, snapshot: snapshot);
      }
    }
  }

  /// 会话消息 -> 结构化对话消息（保持完整内容，交给主控按 token 阈值压缩）。
  List<ChatMessage> _historyMessagesFromSession(Object? rawMessages) {
    if (rawMessages is! List) return const <ChatMessage>[];
    final List<ChatMessage> out = <ChatMessage>[];
    for (final Object? raw in rawMessages) {
      if (raw is! Map) continue;
      final String role = (raw['role'] ?? '').toString();
      final String content = (raw['content'] ?? '').toString().trim();
      if (content.isEmpty) continue;
      if (role == 'user' || role == 'assistant') {
        out.add(ChatMessage(role, content));
      }
    }
    return out;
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

    final String action = (data['action'] as String?) ?? '';
    final bool wantsCreate = action == 'create' ||
        (action.isEmpty &&
            data['agent_id'] == null &&
            data['role'] != null &&
            (data['id'] != null || data['inherit_mode'] != null));
    final bool wantsDelete = action == 'delete';
    final bool wantsAssign = action == 'assign' ||
        (action.isEmpty && data['role'] != null && data['agent_id'] != null);
    final bool wantsUpdatePrompt = action == 'update' || action == 'prompt';

    if (wantsDelete) {
      final String id = (data['id'] as String?) ?? '';
      if (id.isEmpty) {
        res.statusCode = 400;
        _json(res, <String, dynamic>{
          'ok': false,
          'error': 'invalid_argument',
          'message': '缺少 id'
        });
        return;
      }
      if (master!.subAgents.length <= 1) {
        res.statusCode = 409;
        _json(res, <String, dynamic>{
          'ok': false,
          'error': 'last_agent',
          'message': '至少保留一个子 Agent'
        });
        return;
      }
      final bool removed = master!.removeSubAgent(id);
      if (removed) {
        _dynamicAgentIds.remove(id);
        _saveAgents();
      }
      _json(res, <String, dynamic>{'ok': removed, 'removed': removed});
      return;
    }

    if (wantsUpdatePrompt) {
      final SubAgent? agent = master!.subAgents
          .where((SubAgent a) => a.id == ((data['id'] as String?) ?? ''))
          .firstOrNull;
      if (agent == null) {
        res.statusCode = 404;
        _json(res, <String, dynamic>{
          'ok': false,
          'error': 'not_found',
          'message': 'Agent 不存在'
        });
        return;
      }
      final String nextDesc = (data['description'] as String?)?.trim() ?? '';
      if (nextDesc.isEmpty && data['description'] != null) {
        res.statusCode = 400;
        _json(res, <String, dynamic>{
          'ok': false,
          'error': 'invalid_argument',
          'message': '职责描述不能为空'
        });
        return;
      }
      final SubAgent next = agent.copyWith(
        description: nextDesc.isNotEmpty ? nextDesc : null,
        customPrompt: data.containsKey('custom_prompt')
            ? ((data['custom_prompt'] as String?) ?? '')
            : agent.customPrompt,
      );
      master!.registerSubAgent(next);
      _saveAgents();
      _json(res, <String, dynamic>{'ok': true, 'agent': next.toJson()});
      return;
    }

    if (wantsCreate) {
      final String id = ((data['id'] as String?) ?? '').trim();
      final String role = ((data['role'] as String?) ?? 'code').trim().isEmpty
          ? 'code'
          : (data['role'] as String).trim();
      final String description =
          ((data['description'] as String?) ?? '').trim();
      final String inheritRaw =
          ((data['inherit_mode'] as String?) ?? 'none').trim();
      final String inheritMode = inheritRaw.isEmpty ? 'none' : inheritRaw;
      final String? inheritFrom = (data['inherit_from'] as String?)?.trim();
      final String customPrompt =
          ((data['custom_prompt'] as String?) ?? '').trim();
      if (!RegExp(r'^[a-zA-Z0-9_-]{1,40}$').hasMatch(id)) {
        res.statusCode = 400;
        _json(res, <String, dynamic>{
          'ok': false,
          'error': 'invalid_argument',
          'message': 'id 只能包含字母、数字、下划线和短横线（1-40 位）'
        });
        return;
      }
      if (description.isEmpty) {
        res.statusCode = 400;
        _json(res, <String, dynamic>{
          'ok': false,
          'error': 'invalid_argument',
          'message': '缺少 description'
        });
        return;
      }
      if (!SubAgent.inheritModes.contains(inheritMode)) {
        res.statusCode = 400;
        _json(res, <String, dynamic>{
          'ok': false,
          'error': 'invalid_argument',
          'message': 'inherit_mode 仅支持 none / full / summary'
        });
        return;
      }
      if (master!.subAgents.any((SubAgent a) => a.id == id)) {
        res.statusCode = 409;
        _json(res, <String, dynamic>{
          'ok': false,
          'error': 'already_exists',
          'message': 'Agent ID 已存在'
        });
        return;
      }
      SubAgent? parent;
      if (inheritMode != 'none') {
        if (inheritFrom == null || inheritFrom.isEmpty) {
          res.statusCode = 400;
          _json(res, <String, dynamic>{
            'ok': false,
            'error': 'invalid_argument',
            'message': '继承时必须选择 inherit_from'
          });
          return;
        }
        parent = master!.subAgents
            .where((SubAgent a) => a.id == inheritFrom)
            .firstOrNull;
        if (parent == null) {
          res.statusCode = 404;
          _json(res, <String, dynamic>{
            'ok': false,
            'error': 'parent_not_found',
            'message': '要继承的子 Agent 不存在'
          });
          return;
        }
        // 生成/刷新父 Agent 的总结，供仅总结或完整上下文模式使用。
        await parent.ensureSummary();
      }
      final bool coding = role == 'code' || role == 'review';
      final SubAgent child = SubAgent(
        id: id,
        role: role,
        description: description,
        bus: bus,
        models: models,
        logger: logger,
        modelConfigId:
            (data['model_config_id'] as String?)?.trim().isNotEmpty == true
                ? (data['model_config_id'] as String).trim()
                : 'default',
        codeTool: coding ? codeTool : null,
        targetPath: coding ? 'generated_output.txt' : null,
        customPrompt: customPrompt,
      );
      if (parent != null) child.inheritFromParent(parent, mode: inheritMode);
      master!.registerSubAgent(child);
      _dynamicAgentIds.add(id);
      _saveAgents();
      logger.info('agent',
          'created sub agent $id role=$role inherit=$inheritMode from=${parent?.id}');
      _json(res, <String, dynamic>{'ok': true, 'agent': child.toJson()});
      return;
    }

    if (wantsAssign) {
      final String role = (data['role'] as String?) ?? '';
      final String agentId = (data['agent_id'] as String?) ?? '';
      master!.roleAssignments[role] = agentId;
      _json(res, <String, dynamic>{'ok': true});
      return;
    }

    res.statusCode = 400;
    _json(res, <String, dynamic>{
      'ok': false,
      'error': 'invalid_argument',
      'message': '未知的 Agent 操作'
    });
  }

  Future<void> _previewPromptHooks(HttpRequest req, HttpResponse res) async {
    final Map<String, dynamic> data = await _readBody(req);
    final String stage = ((data['stage'] as String?) ?? 'system').trim();
    if (stage == '*' || !PromptHookRegistry.allowedStages.contains(stage)) {
      res.statusCode = 400;
      _json(res, <String, dynamic>{
        'ok': false,
        'error': 'invalid_argument',
        'message': 'stage 仅支持 system / user / plan / summary',
      });
      return;
    }
    final String promptRaw = (data['prompt'] as String?) ?? '';
    final String original =
        promptRaw.trim().isEmpty ? 'ForgeAI prompt hook preview' : promptRaw;
    Map<String, dynamic> context = <String, dynamic>{
      'agent_id': 'preview',
      'preview': true,
    };
    if (data['context'] is Map) {
      context = <String, dynamic>{
        ...context,
        ...Map<String, dynamic>.from(data['context'] as Map),
      };
    }
    final String result =
        await promptHooks.apply(stage, original, context: context);
    _json(res, <String, dynamic>{
      'ok': true,
      'stage': stage,
      'original': original,
      'result': result,
      'changed': result != original,
      'hooks': promptHooks.toJsonList(),
      'traces': promptHooks.tracesToJson(limit: 10),
    });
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
    final List<String> candidates = <String>[
      if (webRoot != null) '$webRoot/console.html',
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

  Map<String, dynamic> _sessionJson(Map<String, dynamic> session) {
    final Map<String, dynamic> copy = <String, dynamic>{
      ...session,
      'messages': List<Map<String, dynamic>>.from(
          (session['messages'] as List? ?? <dynamic>[])
              .whereType<Map>()
              .map((Map m) => Map<String, dynamic>.from(m))),
    };
    final String? jobId = session['job_id']?.toString();
    if (jobId != null) {
      final _RequirementJob? live = _jobs[jobId];
      if (live != null) {
        copy['job'] = live.toJson(master?.queue.tasks);
        copy['job_state'] = live.state;
      }
    }
    return copy;
  }

  /// 存档用的活动精简：保留最近 160 条，超长文本截断，避免会话文件膨胀。
  List<Map<String, dynamic>> _compactActivities(
      List<Map<String, dynamic>> acts) {
    final List<Map<String, dynamic>> list =
        acts.length > 160 ? acts.sublist(acts.length - 160) : acts;
    return list.map((Map<String, dynamic> a) {
      final Map<String, dynamic> out = Map<String, dynamic>.from(a)
        ..remove('streaming');
      final Object? text = out['text'];
      if (text is String && text.length > 4000) {
        out['text'] = '${text.substring(0, 4000)}…';
      }
      final Object? args = out['args'];
      if (args is String && args.length > 1200) {
        out['args'] = '${args.substring(0, 1200)}…';
      }
      return out;
    }).toList(growable: false);
  }

  List<Map<String, dynamic>> _jobChanges(_RequirementJob job) {
    final Map<String, int> byPath = <String, int>{};
    void add(String path, int diff) {
      if (path.isEmpty) return;
      final int prev = byPath[path] ?? 0;
      if (diff > prev) byPath[path] = diff;
    }

    job.results.forEach((String _, AgentResult r) {
      final Map<dynamic, dynamic> out = r.output;
      final Object? applied = out['applied'];
      if (applied is Map && applied['edits'] is List) {
        for (final Object? e in applied['edits'] as List) {
          if (e is Map && e['ok'] == true) {
            add(e['path']?.toString() ?? '',
                e['diff'] is List ? (e['diff'] as List).length : 0);
          }
        }
      }
      final Object? toolOutput = out['tool_output'];
      if (toolOutput is Map && toolOutput['tools_used'] is List) {
        for (final Object? u in toolOutput['tools_used'] as List) {
          if (u is! Map || u['ok'] != true) continue;
          if (u['name'] != 'fs.write' && u['name'] != 'fs.create') continue;
          if (u['result'] is! Map) continue;
          final Map result = u['result'] as Map;
          // 计划模式（dry_run / written:false）没有真正落盘，不算改动。
          if (result['written'] == false || result['dry_run'] == true) continue;
          add(result['path']?.toString() ?? '',
              result['diff_lines'] is num ? (result['diff_lines'] as num).toInt() : 0);
        }
      }
    });
    return byPath.entries
        .map((MapEntry<String, int> e) =>
            <String, dynamic>{'path': e.key, 'diff': e.value})
        .toList(growable: false);
  }


  String _jobReplyText(_RequirementJob job) {
    if (job.state == 'cancelled') {
      return buildJobReplyText(tasks: const [], results: const [], cancelled: true);
    }
    if (job.state == 'failed') {
      return buildJobReplyText(
          tasks: const [], results: const [], failure: job.error ?? '未知错误');
    }
    final List tasks = job.plan?.toJson()['tasks'] as List? ?? <dynamic>[];
    final List<Map<String, Object?>> planned = tasks
        .whereType<Map>()
        .map((Map t) => <String, Object?>{
              'title': t['title'],
              'role': t['role'],
            })
        .toList(growable: false);
    final Map<String, String> titles = <String, String>{
      for (final Task t in master!.queue.tasks) t.id: t.title,
    };
    final List<Map<String, Object?>> results = <Map<String, Object?>>[];
    job.results.forEach((String id, AgentResult r) {
      results.add(<String, Object?>{
        'id': id,
        'title': titles[id] ?? id,
        'error': r.error,
        'text': r.output['model_output']?.toString().trim() ?? '',
      });
    });
    return buildJobReplyText(tasks: planned, results: results);
  }
}

/// 待二次确认的文件操作。确认令牌一次性，确认后立即移除。
class _PendingFileOp {
  final String op;
  final String projectId;
  final String path;
  final String? content;
  final DateTime createdAt;

  const _PendingFileOp({
    required this.op,
    required this.projectId,
    required this.path,
    this.content,
    required this.createdAt,
  });
}

/// 一次异步需求执行。

class _RequirementJob {
  final String id;
  final String requirement;
  final String historyContext;
  final List<ChatMessage> historyMessages;
  final bool planMode;

  /// 本次需求的工具披露档位：minimal / standard / full。
  final String toolMode;
  String state; // running | done | failed | cancelled
  Plan? plan;
  Map<String, AgentResult> results = <String, AgentResult>{};
  final List<Map<String, dynamic>> activities = <Map<String, dynamic>>[];

  /// 本次需求的 token 用量（子 Agent 统计之和）。
  TokenUsage usage = TokenUsage.zero;

  /// 计划模式下挂起的改动（等你点「应用」才落盘）。
  List<Map<String, dynamic>> pendingEdits = <Map<String, dynamic>>[];

  /// 计划模式下是否自动应用（不再逐个确认）。
  bool autoApply = false;

  /// 已应用的改动路径，用于「撤销本次」。
  List<Map<String, dynamic>> appliedPaths = <Map<String, dynamic>>[];
  bool applied = false;

  /// 本次需求对应的任务 id（共享队列里还留有历史任务，展示时必须过滤）。
  Set<String> taskIds = <String>{};
  String? error;
  final DateTime startedAt;
  DateTime? finishedAt;
  final String? sessionId;

  _RequirementJob({
    required this.id,
    required this.requirement,
    required this.planMode,
    this.autoApply = false,
    this.toolMode = 'standard',
    required this.startedAt,
    this.historyContext = '',
    this.historyMessages = const <ChatMessage>[],
    this.sessionId,
  }) : state = 'running';

  Map<String, dynamic> toSummaryJson() => <String, dynamic>{
        'id': id,
        'state': state,
        'requirement': requirement.length > 80
            ? '${requirement.substring(0, 80)}…'
            : requirement,
        'started_at': startedAt.toIso8601String(),
        'finished_at': finishedAt?.toIso8601String(),
      };

  Map<String, dynamic> toJson(List<Task>? tasks) => <String, dynamic>{
        'id': id,
        'state': state,
        'requirement': requirement,
        'plan': plan?.toJson(),
        'usage': usage.toJson(),
        'usage_label': usage.label,
        'activities': List<Map<String, dynamic>>.from(activities),
        'results': results.map(
          (String k, AgentResult v) =>
              MapEntry<String, dynamic>(k, <String, dynamic>{
            'ok': v.ok,
            'state': v.state,
            'error': v.error,
            'applied': v.output['applied'],
            'output': v.output,
          }),
        ),
        'plan_mode': planMode,
        'auto_apply': autoApply,
        'pending_edits': pendingEdits
            .map((Map<String, dynamic> e) => <String, dynamic>{
                  'path': e['path'],
                  'created': e['created'] == true,
                  'diff_lines': e['diff_lines'] ?? 0,
                  'added': e['added'] ?? 0,
                  'removed': e['removed'] ?? 0,
                  'preview': e['preview'] ?? const <Map<String, dynamic>>[],
                })
            .toList(growable: false),
        'can_apply': pendingEdits.isNotEmpty && !applied,
        'applied': applied,
        'applied_paths': appliedPaths,
        'tasks': (tasks ?? <Task>[])
            .where((Task t) => taskIds.contains(t.id))
            .map((Task t) => <String, dynamic>{
                  'id': t.id,
                  'title': t.title,
                  'role': t.role,
                  'state': t.state,
                  'error': t.error,
                  'depends_on': t.dependsOn,
                })
            .toList(growable: false),
        'error': error,
        'started_at': startedAt.toIso8601String(),
        'finished_at': finishedAt?.toIso8601String(),
      };
}
