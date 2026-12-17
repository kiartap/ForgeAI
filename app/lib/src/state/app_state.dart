/// 应用状态：聚合项目、模型、Agent、任务、日志、插件与密钥持久化。
///
/// 修复要点：
///  - 模型 API Key 使用 DiskSecretStore（ChaCha20-Poly1305）持久化，重启不丢；
///  - Workspace 注入二次确认回调（覆盖/删除弹窗确认）；
///  - 注册宿主内置工具，所有角色子 Agent 拥有真实执行能力；
///  - 插件 Host / Runner / 工具注册中心在桌面端完成装配；
///  - 模型配置持久化到数据目录 models.json（只存 apiKeyRef，不存明文）。

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:forgeai_core/forgeai_core.dart';
import 'remote_client.dart';

/// 对话流中的一条消息。
class ChatTurn {
  final String role; // user | ai | system
  String title;
  String text;
  bool error;
  List<String> files;

  /// 随这条消息附上的图片（项目内相对路径），模型需要时自己 img.view 看。
  List<String> attachments;
  final DateTime time;

  ChatTurn({
    required this.role,
    this.title = '',
    this.text = '',
    this.error = false,
    List<String>? files,
    List<String>? attachments,
    DateTime? time,
  })  : files = files ?? <String>[],
        attachments = attachments ?? <String>[],
        time = time ?? DateTime.now();
}

class AppState extends ChangeNotifier {
  final MessageBus bus = MessageBus();
  final Logger logger = Logger();
  final ProjectManager projects;
  late final ModelManager models;
  late final MasterAgent master;

  /// 工具注册中心（宿主内置工具 + 插件工具）。
  AgentToolRegistry toolRegistry = AgentToolRegistry();

  /// MCP server 管理：数据目录 `mcp.json` 里的 server 启动后自动注册工具。
  final McpManager mcp = McpManager();
  List<McpServerStatus> mcpServers = const <McpServerStatus>[];

  /// 远端项目的技能列表（`.forgeai/skills/*/SKILL.md`）。
  List<Map<String, dynamic>> skills = const <Map<String, dynamic>>[];
  String skillsDir = '';
  bool skillsLoaded = false;
  PluginManager pluginManager = PluginManager();
  late PluginHost pluginHost;
  late PluginRunner pluginRunner;
  late PromptHookRegistry promptHooks;

  /// 本地动态创建的子 Agent（工作区切换/重连后重新注册）。
  final List<SubAgent> _customAgents = <SubAgent>[];

  SecretStore? secrets;
  File? _modelsFile;
  File? _agentsFile;
  File? _turnsFile;
  Timer? _turnsSaveTimer;

  /// 是否在 agents.json 中保存动态子 Agent 的完整上下文（关闭时只保存定义与总结）。
  bool persistAgentContext = true;
  bool ready = false;
  String initError = '';

  Workspace? workspace;

  /// UI 注入：危险操作确认弹窗（覆盖/删除）。
  Future<bool> Function(String path, String op, String detail)? confirmDialog;

  final List<AgentMessage> messages = <AgentMessage>[];

  /// 当前需求的子 Agent 实时执行详情（思考 / 工具调用 / 命令结果）。
  final List<Map<String, dynamic>> taskActivities = <Map<String, dynamic>>[];
  final List<ChatTurn> turns = <ChatTurn>[];
  final List<Map<String, dynamic>> changeLog = <Map<String, dynamic>>[];
  Map<String, dynamic>? lastPlan;
  bool busy = false;

  /// 最近一次需求执行的累计 token 用量（状态栏展示）。
  TokenUsage lastUsage = TokenUsage.zero;

  ServerConfig headlessConfig = ServerConfig();
  bool headlessRunning = false;
  String? headlessTokenHint;

  // ── 连接模式：本地 或 远端/局域网无头服务 ───────────────────────
  RemoteClient? _remote;
  bool remoteMode = false;
  bool remoteConnected = false;
  String remoteUrl = '';
  String remoteError = '';
  File? _remoteConfigFile;
  List<Map<String, dynamic>> remotePlugins = <Map<String, dynamic>>[];
  List<Map<String, dynamic>> remoteTools = <Map<String, dynamic>>[];
  List<Map<String, dynamic>> remoteModelsJson = <Map<String, dynamic>>[];
  List<Task> _remoteTasks = <Task>[];
  ChatTurn? _remotePending;
  bool _remotePolling = false;
  String? _remoteJobId;

  bool get isRemote => remoteMode && remoteConnected && _remote != null;
  String get remoteHost {
    try {
      final Uri u = Uri.parse(remoteUrl);
      if (u.hasPort) return '${u.host}:${u.port}';
      return u.host;
    } catch (_) {
      return remoteUrl;
    }
  }

  int get toolCount => isRemote ? remoteTools.length : toolRegistry.count;
  int get pluginCount =>
      isRemote ? remotePlugins.length : pluginManager.all.length;

  AppState() : projects = ProjectManager(logger: Logger()) {
    _init();
  }

  String _baseDir() {
    final String home = Platform.environment['HOME'] ??
        Platform.environment['USERPROFILE'] ??
        '.';
    return '$home${Platform.pathSeparator}ForgeAI';
  }

  Future<void> _init() async {
    try {
      final Directory dataDir =
          Directory('${_baseDir()}${Platform.pathSeparator}data');
      if (!dataDir.existsSync()) dataDir.createSync(recursive: true);
      // 工具箱：把数据目录 bin 与用户配置的额外目录插进命令 PATH。
      Toolchain.configure(
          dataDir: dataDir.path,
          extraPaths: Toolchain.readExtraPaths(dataDir.path));

      // 1) 机器种子 + 磁盘加密密钥库（随机种子，绝不用写死的默认值）。
      final String seed = await loadOrCreateMachineSeed(
        dataDir,
        envSeed: Platform.environment['FORGEAI_MACHINE_SEED'],
      );
      final DiskSecretStore store =
          DiskSecretStore(machineSeed: seed, dataDir: dataDir);
      secrets = store;

      // 2) 模型管理器（持久化加密 Key 与配置）。
      models = ModelManager(secrets: SecretStoreRef(store));
      _modelsFile = File('${dataDir.path}${Platform.pathSeparator}models.json');
      models.loadFromFile(_modelsFile!);
      _agentsFile = File('${dataDir.path}${Platform.pathSeparator}agents.json');
      _turnsFile = File('${dataDir.path}${Platform.pathSeparator}turns.json');
      _uiStateFile = File('${dataDir.path}${Platform.pathSeparator}ui_state.json');
      _loadTurns();
      _loadUiState();
      final String persistCtxEnv =
          (Platform.environment['FORGEAI_PERSIST_AGENT_CONTEXT'] ?? '1')
              .toLowerCase();
      persistAgentContext = persistCtxEnv != '0' && persistCtxEnv != 'false';

      // 3) 主控 Agent。
      master = MasterAgent(
        id: 'master',
        bus: bus,
        models: models,
        queue: TaskQueue(),
        logger: logger,
        modelConfigId: 'default',
      );

      // 3.5) 把值守配置应用到主控与子 Agent（层级上限、派活能力）。
      applySupervisorToMaster();

      // 4) 工具注册中心 + 插件装配（桌面端插件能力）。
      toolRegistry = AgentToolRegistry(
        callTool: (String pluginId, String method, Object? params) async {
          final RpcMessage resp =
              await pluginRunner.call(pluginId, method, params);
          if (resp.type == RpcMessageType.error) {
            return <String, dynamic>{
              'error': resp.error ??
                  <String, dynamic>{'message': 'tool call failed'},
            };
          }
          return resp.result;
        },
        hasPermission: (String pluginId, String permission) =>
            pluginManager.hasPermission(pluginId, permission),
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
            pluginManager.hasPermission(pluginId, permission),
        logger: logger,
      );
      pluginHost = PluginHost(
        manager: pluginManager,
        models: models,
        logger: logger,
        workspaceFor: () => workspace,
        confirm: (String path, String op) async {
          final cb = confirmDialog;
          if (cb == null) return false;
          return cb(path, op, op == 'delete' ? '删除文件: $path' : '覆盖文件: $path');
        },
        toolRegistry: toolRegistry,
        promptHooks: promptHooks,
      );
      final Directory pluginRoot =
          Directory('${dataDir.path}${Platform.pathSeparator}plugins');
      if (!pluginRoot.existsSync()) pluginRoot.createSync(recursive: true);
      pluginRunner = PluginRunner(
        manager: pluginManager,
        logger: logger,
        pluginRoot: pluginRoot.path,
        host: pluginHost,
      );
      toolRegistry.toolMode = toolMode;
      master.attachToolRegistry(toolRegistry);
      master.attachPromptHooks(promptHooks);

      // 5) 事件订阅：消息、计划、结果、错误 → 对话流/改动记录。
      bus.subscribe('all').listen(_onMessage);

      // 6) 恢复持久化动态子 Agent，并注册全部角色子 Agent。
      _loadCustomAgents();
      _registerAgents();

      // 7) 默认项目（应用目录下 workspace）。
      _ensureDefaultProject();

      _remoteConfigFile =
          File('${dataDir.path}${Platform.pathSeparator}remote.json');
      await _restoreRemote(store);

      ready = true;
      notifyListeners();
    } catch (e) {
      initError = e.toString();
      ready = true;
      notifyListeners();
    }
  }

  bool _disposed = false;
  @override
  void dispose() {
    _disposed = true;
    _turnsSaveTimer?.cancel();
    _saveTurns();
    super.dispose();
  }

  void _safeNotify() {
    _scheduleSaveTurns();
    if (!_disposed) notifyListeners();
  }

  /// 桌面端会话持久化：退出/重启后恢复对话记录。
  void _loadTurns() {
    final File? f = _turnsFile;
    turns.clear();
    if (f == null || !f.existsSync()) return;
    try {
      final Object? decoded = jsonDecode(f.readAsStringSync());
      if (decoded is! Map) return;
      final Object? list = decoded['turns'];
      if (list is! List) return;
      for (final Object? raw in list) {
        if (raw is! Map) continue;
        final Map<String, dynamic> m = Map<String, dynamic>.from(raw);
        turns.add(ChatTurn(
          role: (m['role'] ?? 'ai').toString(),
          title: (m['title'] ?? '').toString(),
          text: (m['text'] ?? '').toString(),
          error: m['error'] == true,
          files:
              (m['files'] as List?)?.map((dynamic e) => e.toString()).toList(),
          attachments: (m['attachments'] as List?)
              ?.map((dynamic e) => e.toString())
              .toList(),
          time: DateTime.tryParse((m['time'] ?? '').toString()),
        ));
      }
    } catch (_) {
      turns.clear();
    }
  }

  void _scheduleSaveTurns() {
    _turnsSaveTimer?.cancel();
    _turnsSaveTimer = Timer(const Duration(milliseconds: 400), _saveTurns);
  }

  void _saveTurns() {
    final File? f = _turnsFile;
    if (f == null) return;
    try {
      if (!f.parent.existsSync()) f.parent.createSync(recursive: true);
      final File tmp = File('${f.path}.tmp');
      tmp.writeAsStringSync(jsonEncode(<String, dynamic>{
        'version': 1,
        'turns': turns
            .map((ChatTurn t) => <String, dynamic>{
                  'role': t.role,
                  'title': t.title,
                  'text': t.text,
                  'error': t.error,
                  'files': t.files,
                  'attachments': t.attachments,
                  'time': t.time.toIso8601String(),
                })
            .toList(growable: false),
      }));
      tmp.renameSync(f.path);
    } catch (_) {}
  }

  void _ensureDefaultProject() {
    if (projects.all.isNotEmpty) {
      _bindWorkspace(projects.all.first);
      return;
    }
    final String root = '${_baseDir()}${Platform.pathSeparator}workspace';
    final Directory dir = Directory(root);
    if (!dir.existsSync()) dir.createSync(recursive: true);
    final Project p = projects.create(
      id: 'default',
      name: '默认工作区',
      rootPath: root,
    );
    _bindWorkspace(p);
  }

  /// 为项目创建工作区（带确认回调、版本快照、内置工具）。
  /// 读取 mcp.json 并连接启用的 MCP server（失败只记日志）。
  Future<void> _loadMcp() async {
    try {
      final Directory dataDir =
          Directory('${_baseDir()}${Platform.pathSeparator}data');
      final String path = '${dataDir.path}${Platform.pathSeparator}mcp.json';
      final List<McpServerConfig> configs = McpConfigStore(path).load();
      mcpServers = await mcp.load(configs, registry: toolRegistry);
      if (configs.isNotEmpty) {
        logger.info('mcp', '已加载 ${configs.length} 个 MCP server');
      }
      _safeNotify();
    } catch (e) {
      logger.warn('mcp', 'MCP 初始化失败: $e');
    }
  }

  Future<void> loadSkills() async {
    if (!isRemote) {
      skillsLoaded = true;
      _safeNotify();
      return;
    }
    try {
      final Map<String, dynamic> r = await _remote!.skills();
      skills = ((r['skills'] as List?) ?? <dynamic>[])
          .whereType<Map>()
          .map((Map e) => Map<String, dynamic>.from(e))
          .toList(growable: false);
      skillsDir = (r['dir'] ?? '').toString();
    } catch (e) {
      logger.warn('skills', '读取技能失败: $e');
    }
    skillsLoaded = true;
    _safeNotify();
  }

  Future<String?> saveSkill({
    String? id,
    required String name,
    String description = '',
    required String content,
    bool enabled = true,
  }) async {
    if (!isRemote) return '本地模式请在网页端或服务端管理技能';
    try {
      final Map<String, dynamic> r = await _remote!.saveSkill(<String, dynamic>{
        'id': id ?? '',
        'name': name,
        'description': description,
        'content': content,
        'enabled': enabled,
      });
      if (r['ok'] == true) {
        await loadSkills();
        return null;
      }
      return (r['message'] ?? r['error'] ?? '保存失败').toString();
    } catch (e) {
      return '保存失败：$e';
    }
  }

  Future<void> deleteSkill(String id) async {
    if (!isRemote) return;
    try {
      await _remote!.deleteSkill(id);
      await loadSkills();
    } catch (e) {
      logger.warn('skills', '删除技能失败: $e');
    }
  }

  Future<void> toggleSkill(String id, bool enabled) async {
    if (!isRemote) return;
    try {
      await _remote!.toggleSkill(id, enabled);
      await loadSkills();
    } catch (e) {
      logger.warn('skills', '切换技能失败: $e');
    }
  }

  /// 重新读取 mcp.json 并重连全部 MCP server（设置页「重载」用）。
  Future<void> reloadMcp() async {
    await _loadMcp();
    mcpServers = await mcp.reloadAll();
    _safeNotify();
  }

  void _bindWorkspace(Project project) {
    workspace = Workspace(
      project: project,
      policy: PermissionPolicy()
        ..grant(Permission.read)
        ..grant(Permission.write)
        ..grant(Permission.terminal),
      logger: logger,
      requestConfirm: (String path, String op, String detail) async {
        final cb = confirmDialog;
        if (cb == null) return false;
        return cb(path, op, detail);
      },
    );
    registerBuiltinTools(toolRegistry, workspace: workspace!);
    _registerAgents();
    // 项目规约 + 仓库地图：让主控与子 Agent 先认识仓库再动手。
    final WorkspaceContext ctx = WorkspaceContext(root: project.rootPath);
    master.attachContextProvider((String taskText) => ctx.forTask(taskText));
    // 自我配置：给 Agent 技能库、MCP 配置与环境安装能力，它能自己补工具。
    registerSelfConfigTools(
      toolRegistry,
      policy: workspace!.policy,
      skills: () => ctx.skills,
      mcp: mcp,
      mcpStore: McpConfigStore(
          '${_baseDir()}${Platform.pathSeparator}data${Platform.pathSeparator}mcp.json'),
      reloadMcp: reloadMcp,
      dataDir: '${_baseDir()}${Platform.pathSeparator}data',
    );
    unawaited(_loadMcp());
  }

  /// 环境记录账本：Agent 给自己补过什么（与网页端 <data-dir>/env.json 同一份）。
  EnvRecord get envRecord =>
      EnvRecord('${_baseDir()}${Platform.pathSeparator}data');

  /// 当前可放静态二进制的目录（已插在 Agent PATH 最前面）。
  String get envBinDir => Toolchain.active.binDir;

  /// 探测本机命令（与网页端「环境自检」同一套探测）。
  Future<List<ToolStatus>> probeTools() => Toolchain.active.probe();

  String get envPackageManager => Toolchain.active.packageManager;

  /// 这个命令有没有「不用 root 的静态二进制」装法。
  Map<String, dynamic>? envStaticPlan(String name) => Toolchain.staticPlan(name);

  /// 注册全部角色子 Agent：全部绑定 default 模型并注入内置工具；
  /// code/review 额外绑定 CodeTool（文本文件块落盘，自动快照）。
  void _registerAgents() {
    final CodeTool? codeTool = workspace == null
        ? null
        : CodeTool(workspace: workspace!, logger: logger);
    const List<String> roles = <String>[
      'code',
      'review',
      'search',
      'terminal',
      'build',
      'test'
    ];
    master.clearSubAgents();
    for (final String role in roles) {
      final bool coding = role == 'code' || role == 'review';
      master.registerSubAgent(SubAgent(
        id: 'sub-$role',
        role: role,
        description: _roleDesc(role),
        bus: bus,
        models: models,
        logger: logger,
        modelConfigId: 'default',
        codeTool: coding ? codeTool : null,
        toolRegistry: toolRegistry,
      ));
    }
    // 恢复本地动态创建的子 Agent（远端模式下由远端列表接管）。
    // 切换工作区时重新绑定 CodeTool，避免继续写入旧项目目录。
    if (!isRemote) {
      for (final SubAgent a in _customAgents) {
        final bool coding = a.role == 'code' || a.role == 'review';
        a.rebindCodeTool(coding ? codeTool : null);
        a.toolRegistry = toolRegistry;
        a.promptHooks ??= promptHooks;
        master.registerSubAgent(a);
      }
    }
  }

  /// 从数据目录恢复动态子 Agent（定义、继承关系、总结/上下文）。
  void _loadCustomAgents() {
    final File? f = _agentsFile;
    if (f == null || !f.existsSync()) return;
    try {
      final Object? decoded = jsonDecode(f.readAsStringSync());
      if (decoded is! Map) return;
      final Object? rawAgents = decoded['agents'];
      if (rawAgents is! List) return;
      const Set<String> reserved = <String>{
        'sub-code',
        'sub-review',
        'sub-search',
        'sub-terminal',
        'sub-build',
        'sub-test',
      };
      for (final Object? raw in rawAgents) {
        if (raw is! Map) continue;
        final SubAgent? a = SubAgent.fromStorageJson(
          Map<String, dynamic>.from(raw),
          bus: bus,
          models: models,
          logger: logger,
          codeTool: null,
          toolRegistry: toolRegistry,
          promptHooks: promptHooks,
        );
        if (a == null || reserved.contains(a.id)) continue;
        if (_customAgents.any((SubAgent e) => e.id == a.id)) continue;
        _customAgents.add(a);
      }
      logger.info('agent', '已恢复 ${_customAgents.length} 个本地动态子 Agent');
    } catch (e) {
      logger.warn('agent', '恢复本地动态子 Agent 失败: $e');
    }
  }

  /// 原子保存动态子 Agent 到数据目录。
  void _saveCustomAgents() {
    final File? f = _agentsFile;
    if (f == null) return;
    try {
      if (!f.parent.existsSync()) f.parent.createSync(recursive: true);
      final File tmp = File('${f.path}.tmp');
      tmp.writeAsStringSync(jsonEncode(<String, dynamic>{
        'version': 1,
        'include_context': persistAgentContext,
        'agents': _customAgents
            .map((SubAgent a) =>
                a.toStorageJson(includeContext: persistAgentContext))
            .toList(growable: false),
      }));
      tmp.renameSync(f.path);
    } catch (e) {
      logger.warn('agent', '保存本地动态子 Agent 失败: $e');
    }
  }

  /// 切换是否保存完整上下文（默认保存；关闭后只保存定义、继承关系与总结）。
  void setPersistAgentContext(bool enabled) {
    if (persistAgentContext == enabled) return;
    persistAgentContext = enabled;
    _saveCustomAgents();
    _safeNotify();
  }

  /// 清空提示词钩子调试轨迹并刷新界面。
  void clearHookTraces() {
    promptHooks.clearTraces();
    _safeNotify();
  }

  static String _roleDesc(String role) {
    switch (role) {
      case 'code':
        return '读写工作区文件、编写与修改代码';
      case 'review':
        return '审查代码质量、安全与可维护性';
      case 'search':
        return '检索项目文件与符号';
      case 'terminal':
        return '执行终端命令';
      case 'build':
        return '构建项目并分析构建错误';
      case 'test':
        return '运行测试并汇总结果';
      default:
        return '负责 $role 任务';
    }
  }

  void _onMessage(AgentMessage m) {
    messages.add(m);
    if (messages.length > 500) messages.removeRange(0, messages.length - 500);
    final Map<String, dynamic> payload = m.payload;

    if (m.type == MessageType.plan) {
      lastPlan = payload;
      _safeNotify();
      return;
    }
    if (m.type == MessageType.status) {
      final Object? act = payload['activity'];
      if (act is Map) {
        final Map<String, dynamic> item = Map<String, dynamic>.from(act);
        item['task_id'] = m.taskId;
        item['agent_id'] = m.agentId;
        item['at'] = m.timestamp.toIso8601String();
        mergeActivity(taskActivities, item);
        if (taskActivities.length > 400) {
          taskActivities.removeRange(0, taskActivities.length - 400);
        }
        _safeNotify();
        return;
      }
    }
    if (m.type == MessageType.status && payload['stream'] == true) {
      // 流式预览：更新最后一条 ai 气泡。
      final String preview = (payload['preview'] ?? '').toString();
      if (preview.isNotEmpty) {
        _upsertStreamingTurn(preview);
      }
      return;
    }
    if (m.type == MessageType.result) {
      final String text = (payload['model_output'] ?? '').toString().trim();
      final List<String> files = <String>[];
      final Object? applied = payload['applied'];
      if (applied is Map && applied['edits'] is List) {
        for (final Object? e in applied['edits'] as List) {
          if (e is Map && e['ok'] == true && e['path'] != null) {
            files.add(e['path'].toString());
            _recordChange(e['path'].toString(),
                ((e['diff'] as List?) ?? <dynamic>[]).length);
          }
        }
      }
      final Object? toolOut = payload['tool_output'];
      if (toolOut is Map && toolOut['tools_used'] is List) {
        for (final Object? t in toolOut['tools_used'] as List) {
          if (t is Map &&
              t['ok'] == true &&
              (t['name'] == 'fs.write' || t['name'] == 'fs.create')) {
            final Object? r = t['result'];
            if (r is Map && r['path'] != null) {
              files.add(r['path'].toString());
              _recordChange(r['path'].toString(),
                  (r['diff_lines'] as num?)?.toInt() ?? 0);
            }
          }
        }
      }
      _removeStreamingTurn();
      turns.add(ChatTurn(
        role: 'ai',
        title: '${m.agentId} · ${m.state}',
        text: text.isEmpty ? (files.isEmpty ? '已完成' : '已写入文件') : text,
        files: files,
      ));
      _safeNotify();
      return;
    }
    if (m.type == MessageType.error) {
      _removeStreamingTurn();
      turns.add(ChatTurn(
        role: 'system',
        title: '${m.agentId} 执行失败',
        text: (payload['error'] ?? '未知错误').toString(),
        error: true,
      ));
      _safeNotify();
      return;
    }
    if (m.type == MessageType.dispatch) {
      _safeNotify();
      return;
    }
    _safeNotify();
  }

  void _recordChange(String path, int diffLines) {
    changeLog.removeWhere((Map<String, dynamic> c) => c['path'] == path);
    changeLog.insert(0, <String, dynamic>{'path': path, 'diff': diffLines});
    if (changeLog.length > 100) changeLog.removeLast();
  }

  ChatTurn? _streamingTurn;
  void _upsertStreamingTurn(String preview) {
    if (_streamingTurn == null || !turns.contains(_streamingTurn)) {
      _streamingTurn = ChatTurn(role: 'ai', title: '正在生成…', text: preview);
      turns.add(_streamingTurn!);
    } else {
      _streamingTurn!.text = preview;
    }
    _safeNotify();
  }

  void _removeStreamingTurn() {
    if (_streamingTurn != null) {
      turns.remove(_streamingTurn);
      _streamingTurn = null;
    }
  }

  /// 打开或创建项目。
  void openProject(
      {required String id, required String name, required String root}) {
    Project? existing;
    for (final Project p in projects.all) {
      if (p.id == id) existing = p;
    }
    final Project p =
        existing ?? projects.create(id: id, name: name, rootPath: root);
    projects.switchTo(p.id);
    _bindWorkspace(p);
    _safeNotify();
  }

  /// 工具档位（与网页端一致）：minimal 精简 / standard 标准 / full 全部。
  String toolMode = 'standard';

  /// 多 Agent 值守参数（与网页端「多 Agent」设置同一套字段）。
  SupervisorConfig supervisorConfig = SupervisorConfig();

  File? _uiStateFile;

  /// 修改值守参数：立即作用到主控并落盘。
  void setSupervisorConfig(SupervisorConfig cfg) {
    supervisorConfig = cfg;
    applySupervisorToMaster();
    _saveUiState();
    _safeNotify();
  }

  /// 把配置应用到主控与所有子 Agent（含层级上限与派活能力）。
  void applySupervisorToMaster() {
    master.supervisor = supervisorConfig;
    for (final SubAgent a in master.subAgents) {
      master.attachDelegate(a);
    }
  }

  /// 切换工具档位：立即作用到工具注册表，并落盘记住。
  void setToolMode(String mode) {
    final String m = AgentToolRegistry.toolModes.contains(mode)
        ? mode
        : 'standard';
    toolMode = m;
    toolRegistry.toolMode = m;
    _saveUiState();
    _safeNotify();
  }

  void _loadUiState() {
    final File? f = _uiStateFile;
    if (f == null || !f.existsSync()) return;
    try {
      final Object? decoded = jsonDecode(f.readAsStringSync());
      if (decoded is! Map) return;
      final String m = (decoded['tool_mode'] ?? '').toString();
      if (AgentToolRegistry.toolModes.contains(m)) toolMode = m;
      final Object? sv = decoded['supervisor'];
      if (sv is Map) {
        // 主控这时还没建好，装配完再统一应用。
        supervisorConfig =
            SupervisorConfig.fromJson(Map<String, dynamic>.from(sv));
      }
    } catch (_) {
      // 配置坏了就用默认，不打断启动。
    }
  }

  void _saveUiState() {
    final File? f = _uiStateFile;
    if (f == null) return;
    try {
      if (!f.parent.existsSync()) f.parent.createSync(recursive: true);
      f.writeAsStringSync(jsonEncode(<String, dynamic>{
        'tool_mode': toolMode,
        'supervisor': supervisorConfig.toJson(),
      }));
    } catch (_) {
      // 写不了就算了，档位只影响本次会话。
    }
  }

  /// 待发附件（选了图片但还没提交）：两端同一套语义，提交后清空。
  final List<String> draftAttachments = <String>[];

  void addAttachment(String path) {
    final String p = path.trim();
    if (p.isEmpty || draftAttachments.contains(p)) return;
    draftAttachments.add(p);
    _safeNotify();
  }

  void removeAttachment(String path) {
    draftAttachments.remove(path);
    _safeNotify();
  }

  void clearAttachments() {
    if (draftAttachments.isEmpty) return;
    draftAttachments.clear();
    _safeNotify();
  }

  /// 提交需求：后台执行，不阻塞 UI；期间可取消。
  Future<void> submitRequirement(String requirement,
      {bool planMode = false, bool autoApply = false}) async {
    final String text = requirement.trim();
    if ((text.isEmpty && draftAttachments.isEmpty) || busy) return;
    final List<String> attachments = List<String>.of(draftAttachments);
    draftAttachments.clear();
    // 主控 AI 拿到本会话中用户发过的全部内容（含助手回复），
    // 是否压缩由主控按当前模型的上下文窗口与 70%~80% 阈值统一处理。
    final List<ChatMessage> history = _conversationMessages();
    taskActivities.clear();
    if (isRemote) {
      await _submitRemote(text,
          planMode: planMode,
          autoApply: autoApply,
          history: history,
          attachments: attachments);
      return;
    }
    turns.add(ChatTurn(role: 'user', text: text, attachments: attachments));
    busy = true;
    master.usageTotals = TokenUsage.zero;
    _safeNotify();
    try {
      final AgentResult r = await master.execute(AgentTask(
        id: 'req-${DateTime.now().millisecondsSinceEpoch}',
        title: '用户需求',
        description: requirementWithAttachments(text, attachments),
        role: 'master',
        context: <String, dynamic>{
          'history_messages': List<ChatMessage>.of(history),
        },
      ));
      if (r.state == TaskState.cancelled) {
        turns.add(ChatTurn(role: 'system', title: '已取消', text: '任务已取消。'));
      } else if (!r.ok && r.error != null) {
        turns.add(ChatTurn(
            role: 'system', title: '执行失败', text: r.error!, error: true));
      } else if (r.ok && turns.isEmpty) {
        turns.add(ChatTurn(role: 'ai', title: 'ForgeAI', text: '需求已执行完成。'));
      }
    } catch (e) {
      turns.add(ChatTurn(
          role: 'system', title: '执行失败', text: e.toString(), error: true));
    } finally {
      busy = false;
      lastUsage = master.usageTotals;
      _saveCustomAgents();
      _safeNotify();
    }
  }

  /// 桌面对话流中的全部有效消息（不截断；压缩交给主控按 token 阈值处理）。
  List<ChatMessage> _conversationMessages() {
    final List<ChatMessage> out = <ChatMessage>[];
    for (final ChatTurn t in turns) {
      if ((t.role != 'user' && t.role != 'ai') ||
          t.text.trim().isEmpty ||
          t.title == 'ForgeAI · 执行中' ||
          t.title == '正在生成…') {
        continue;
      }
      final String body = t.role == 'user' && t.attachments.isNotEmpty
          ? requirementWithAttachments(t.text.trim(), t.attachments)
          : t.text.trim();
      out.add(ChatMessage(t.role == 'user' ? 'user' : 'assistant', body));
    }
    return out;
  }

  Future<void> cancelAll() async {
    if (isRemote) {
      try {
        await _remote!.cancel();
      } catch (e) {
        remoteError = '取消失败：$e';
      }
      _safeNotify();
      return;
    }
    master.queue.cancelAll();
    _safeNotify();
  }

  void clearConversation() {
    turns.clear();
    lastPlan = null;
    changeLog.clear();
    _saveTurns();
    _safeNotify();
  }

  /// 保存模型配置并持久化（Key 加密存入磁盘密钥库）。
  Future<void> saveModel({
    required String baseUrl,
    required String modelId,
    required String apiKey,
    int? contextWindow,
    bool? contextWindowAuto,
    double? contextCompressRatio,
    String? thinkingLevel,
    int? thinkingBudget,
    List<String>? availableModels,
    List<String>? reasoningEfforts,
  }) async {
    if (isRemote) {
      final Map<String, dynamic> r = await _remote!.configureModel(
        <String, dynamic>{
          'name': '默认模型',
          'base_url': baseUrl,
          'model_id': modelId,
          'api_key': apiKey,
          if (contextWindow != null) 'context_window': contextWindow,
          if (contextWindowAuto != null)
            'context_window_auto': contextWindowAuto,
          if (contextCompressRatio != null)
            'context_compress_ratio': contextCompressRatio,
          if (thinkingLevel != null) 'thinking_level': thinkingLevel,
          if (thinkingBudget != null) 'thinking_budget': thinkingBudget,
          if (availableModels != null) 'available_models': availableModels,
          if (reasoningEfforts != null) 'reasoning_efforts': reasoningEfforts,
        },
      );
      if (r['ok'] != true) {
        throw RemoteException(
            (r['message'] ?? r['error'] ?? '保存失败').toString());
      }
      await _reloadRemoteModels();
      _safeNotify();
      return;
    }
    final ModelConfig? old = models.get('default');
    await models.configure(
      id: 'default',
      name: '默认模型',
      baseUrl: baseUrl,
      modelId: modelId,
      apiKey: apiKey,
      contextWindow: contextWindow ?? old?.contextWindow ?? 128000,
      contextWindowAuto: contextWindowAuto ?? old?.contextWindowAuto ?? true,
      contextCompressRatio:
          contextCompressRatio ?? old?.contextCompressRatio ?? 0.75,
      maxTokens: old?.maxTokens ?? 8192,
      thinkingLevel: thinkingLevel ?? old?.thinkingLevel ?? 'default',
      thinkingBudget: thinkingBudget ?? old?.thinkingBudget ?? 0,
      availableModels:
          availableModels ?? old?.availableModels ?? const <String>[],
      reasoningEfforts:
          reasoningEfforts ?? old?.reasoningEfforts ?? const <String>[],
    );
    if (_modelsFile != null) models.saveToFile(_modelsFile!);
    _safeNotify();
    // 新模型或尚无档位信息时，自动从上游 /models 拉取可用模型与思考档位。
    final ModelConfig? saved = models.get('default');
    if (saved != null &&
        (saved.reasoningEfforts.isEmpty || saved.availableModels.isEmpty)) {
      final ({List<String> models, List<String> efforts, String? error}) d =
          await discoverModels();
      if (d.error == null && d.models.isNotEmpty) {
        models.register(saved.copyWith(
          availableModels: d.models,
          reasoningEfforts:
              d.efforts.isEmpty ? saved.reasoningEfforts : d.efforts,
        ));
        if (_modelsFile != null) models.saveToFile(_modelsFile!);
        _safeNotify();
      }
    }
  }

  Future<bool> testModel() async {
    if (isRemote) {
      try {
        final Map<String, dynamic> r = await _remote!.testModel();
        return r['ok'] == true;
      } catch (_) {
        return false;
      }
    }
    final ModelConfig? cfg = models.get('default');
    if (cfg == null) return false;
    return models.client.testConnection(cfg);
  }

  /// 读取上游 /models：拿到可用模型 ID 与该模型声明的思考档位。
  /// 上游未声明时返回空列表，由用户手工填写。
  Future<({List<String> models, List<String> efforts, String? error})>
      discoverModels({
    String? baseUrl,
    String? modelId,
    String? apiKey,
  }) async {
    final ModelConfig? cfg = models.get('default');
    final String url = (baseUrl ?? cfg?.baseUrl ?? '').trim();
    final String mid = (modelId ?? cfg?.modelId ?? '').trim();
    final String key = (apiKey ?? '').trim();
    if (url.isEmpty) {
      return (
        models: const <String>[],
        efforts: const <String>[],
        error: '请先填写 Base URL'
      );
    }
    if (isRemote) {
      try {
        final Map<String, dynamic> r = await _remote!.discoverModels();
        if (r['ok'] != true) {
          return (
            models: const <String>[],
            efforts: const <String>[],
            error: (r['message'] ?? r['error'] ?? '获取失败').toString()
          );
        }
        final List<String> ms =
            ((r['available_models'] as List?) ?? const <Object?>[])
                .map((Object? e) => e.toString())
                .toList();
        final List<String> es =
            ((r['reasoning_efforts'] as List?) ?? const <Object?>[])
                .map((Object? e) => e.toString())
                .toList();
        return (models: ms, efforts: es, error: null);
      } catch (e) {
        return (
          models: const <String>[],
          efforts: const <String>[],
          error: '获取失败：$e'
        );
      }
    }
    String keyRef = cfg?.apiKeyRef ?? 'model/default/key';
    if (key.isNotEmpty) {
      keyRef = 'model/default/key';
      await models.modelClient.secrets.setEncrypted(keyRef, key);
    }
    final ModelConfig probe = ModelConfig(
      id: 'probe',
      name: 'probe',
      baseUrl: url,
      apiKeyRef: keyRef,
      modelId: mid.isEmpty ? 'probe' : mid,
      timeout: const Duration(seconds: 20),
    );
    try {
      final List<RemoteModelInfo> remote =
          await models.modelClient.fetchModelCapabilities(probe);
      final RemoteModelInfo? cur = remote
          .where((RemoteModelInfo m) => mid.isEmpty || m.id == mid)
          .firstOrNull;
      List<String> efforts = cur?.reasoningEfforts ?? const <String>[];
      // 多数代理的 /models 只回 id，不声明档位；这时实测一次，别让用户自己瞎填。
      if (efforts.isEmpty) {
        final EffortProbeResult p =
            await models.modelClient.probeReasoningEfforts(probe);
        if (p.efforts.isNotEmpty) efforts = p.efforts;
      }
      return (
        models: remote.map((RemoteModelInfo m) => m.id).toList(),
        efforts: efforts,
        error: null
      );
    } catch (e) {
      return (
        models: const <String>[],
        efforts: const <String>[],
        error: '获取失败：$e'
      );
    }
  }

  /// 工作区文件操作（供 UI 面板使用）。
  Workspace? get ws => workspace;

  Future<String?> undoFile(String path) async {
    final String? content = workspace?.undo(path);
    _safeNotify();
    return content;
  }

  List<Task> get tasks => isRemote ? _remoteTasks : master.queue.tasks;

  List<SubAgent> get subAgents => master.subAgents;

  void assignAgent(String role, String agentId) {
    master.roleAssignments[role] = agentId;
    _safeNotify();
    if (isRemote) {
      unawaited(_remote!.assignAgent(role, agentId).catchError((Object e) {
        remoteError = '分配失败：$e';
        _safeNotify();
      }));
    }
  }

  /// 单任务控制：pause / resume / cancel / retry / rerun。
  Future<bool> controlTask(String action, String id, {bool run = true}) async {
    bool ok = false;
    switch (action) {
      case 'pause':
        ok = master.queue.pause(id);
        break;
      case 'resume':
        ok = master.queue.resume(id);
        break;
      case 'cancel':
        ok = master.queue.cancel(id);
        break;
      case 'retry':
        ok = master.queue.retry(id);
        break;
      case 'rerun':
        ok = master.queue.rerun(id);
        break;
    }
    if (ok &&
        run &&
        (action == 'resume' || action == 'retry' || action == 'rerun')) {
      unawaited(master.runQueue().then((_) {
        _saveCustomAgents();
        _safeNotify();
      }));
    }
    logger.info('ui', '$action $id -> $ok');
    _safeNotify();
    return ok;
  }

  // ── 连接模式：本地 / 远程无头服务 ───────────────────────────────

  File _remoteJsonFile() {
    final Directory dataDir =
        Directory('${_baseDir()}${Platform.pathSeparator}data');
    if (!dataDir.existsSync()) dataDir.createSync(recursive: true);
    return File('${dataDir.path}${Platform.pathSeparator}remote.json');
  }

  Future<void> _restoreRemote(SecretStore store) async {
    try {
      final File f = _remoteConfigFile ?? _remoteJsonFile();
      if (!f.existsSync()) return;
      final Object? decoded = jsonDecode(f.readAsStringSync());
      if (decoded is! Map) return;
      final String url = (decoded['url'] ?? '').toString();
      final bool active = decoded['active'] == true;
      remoteUrl = url;
      if (url.isEmpty || !active) return;
      final String token = await store.getDecrypted('remote/token') ?? '';
      if (token.isEmpty) return;
      await connectRemote(url, token);
    } catch (e) {
      remoteError = '自动连接远程服务失败：$e';
      remoteMode = false;
      remoteConnected = false;
      _remote?.close();
      _remote = null;
    }
  }

  /// 连接远程 ForgeAI 无头服务：登录、拉取模型/Agent/插件/工具并切换为远程模式。
  Future<void> connectRemote(String url, String token) async {
    final String normalized = RemoteClient.normalizeUrl(url);
    if (normalized.isEmpty) throw RemoteException('请填写服务地址');
    final RemoteClient client = RemoteClient(normalized);
    await client.login(token);
    final Map<String, dynamic> modelsResp = await client.getJson('/api/models');
    final Map<String, dynamic> agentsResp = await client.agents();
    final Map<String, dynamic> toolsResp = await client.tools();
    final Map<String, dynamic> pluginsResp = await client.plugins();

    _remote?.close();
    _remote = client;
    remoteUrl = normalized;
    remoteMode = true;
    remoteConnected = true;
    remoteError = '';
    _remoteTasks = <Task>[];

    remoteModelsJson = ((modelsResp['models'] as List?) ?? <dynamic>[])
        .whereType<Map>()
        .map((Map e) => Map<String, dynamic>.from(e))
        .toList(growable: false);
    _applyRemoteModels();

    _applyRemoteAgents(agentsResp);

    remoteTools = ((toolsResp['tools'] as List?) ?? <dynamic>[])
        .whereType<Map>()
        .map((Map e) => Map<String, dynamic>.from(e))
        .toList(growable: false);
    remotePlugins = ((pluginsResp['plugins'] as List?) ?? <dynamic>[])
        .whereType<Map>()
        .map((Map e) => Map<String, dynamic>.from(e))
        .toList(growable: false);

    // 持久化连接（Token 加密存储，明文不落盘）。
    try {
      final SecretStore? store = secrets;
      if (store != null) await store.setEncrypted('remote/token', token);
      final File f = _remoteConfigFile ?? _remoteJsonFile();
      f.writeAsStringSync(jsonEncode(<String, dynamic>{
        'url': normalized,
        'active': true,
      }));
    } catch (e) {
      logger.warn('remote', '保存连接配置失败：$e');
    }
    logger.info('remote', '已连接 $normalized');
    _safeNotify();
  }

  void _applyRemoteAgents(Map<String, dynamic> agentsResp) {
    master.roleAssignments.clear();
    master.clearSubAgents();
    final List<dynamic> agentsList =
        (agentsResp['agents'] as List?) ?? <dynamic>[];
    for (final Object? a in agentsList) {
      if (a is! Map) continue;
      final String id = (a['id'] ?? '').toString();
      final String role = (a['role'] ?? '').toString();
      if (id.isEmpty || role.isEmpty) continue;
      master.registerSubAgent(SubAgent(
        id: id,
        role: role,
        description: (a['description'] ?? '').toString(),
        bus: bus,
        models: models,
        logger: logger,
        modelConfigId: (a['model_config_id'] ?? 'default').toString(),
        inheritFrom: (a['inherit_from'] as String?)?.trim().isEmpty == true
            ? null
            : a['inherit_from'] as String?,
        inheritMode: (a['inherit_mode'] ?? 'none').toString(),
        inheritedSummary: (a['inherited_summary'] ?? '').toString(),
        selfSummary: (a['summary'] ?? '').toString(),
        customPrompt: (a['custom_prompt'] ?? '').toString(),
      ));
    }
    final Object? assign = agentsResp['assignments'];
    if (assign is Map) {
      assign.forEach((Object? k, Object? v) {
        if (k != null && v != null)
          master.roleAssignments[k.toString()] = v.toString();
      });
    }
  }

  Future<void> _reloadRemoteAgents() async {
    final RemoteClient? c = _remote;
    if (c == null) return;
    final Map<String, dynamic> resp = await c.agents();
    _applyRemoteAgents(resp);
    _safeNotify();
  }

  /// 创建一个新的子 Agent；[inheritMode] 为 none / full / summary。
  /// 返回 null 表示成功，否则返回错误提示。
  Future<String?> createSubAgent({
    required String id,
    required String role,
    required String description,
    String inheritMode = 'none',
    String? inheritFrom,
    String customPrompt = '',
  }) async {
    final String aid = id.trim();
    final String desc = description.trim();
    if (!RegExp(r'^[a-zA-Z0-9_-]{1,40}$').hasMatch(aid)) {
      return 'ID 只能包含字母、数字、下划线和短横线（1-40 位）';
    }
    if (desc.isEmpty) return '请填写职责描述';
    if (!SubAgent.inheritModes.contains(inheritMode)) {
      return '不支持的继承模式';
    }
    if (master.subAgents.any((SubAgent a) => a.id == aid)) {
      return 'Agent ID 已存在';
    }
    if (isRemote) {
      try {
        final Map<String, dynamic> r =
            await _remote!.createAgent(<String, dynamic>{
          'id': aid,
          'role': role,
          'description': desc,
          'inherit_mode': inheritMode,
          if (inheritFrom != null && inheritMode != 'none')
            'inherit_from': inheritFrom,
          if (customPrompt.trim().isNotEmpty)
            'custom_prompt': customPrompt.trim(),
        });
        if (r['ok'] != true)
          return (r['message'] ?? r['error'] ?? '创建失败').toString();
        await _reloadRemoteAgents();
        return null;
      } catch (e) {
        return e.toString();
      }
    }
    SubAgent? parent;
    if (inheritMode != 'none') {
      if (inheritFrom == null || inheritFrom.isEmpty) return '请选择要继承的旧子 Agent';
      for (final SubAgent a in master.subAgents) {
        if (a.id == inheritFrom) {
          parent = a;
          break;
        }
      }
      if (parent == null) return '要继承的子 Agent 不存在';
      await parent.ensureSummary();
    }
    final bool coding = role == 'code' || role == 'review';
    final SubAgent child = SubAgent(
      id: aid,
      role: role,
      description: desc,
      bus: bus,
      models: models,
      logger: logger,
      modelConfigId: 'default',
      codeTool: coding && workspace != null
          ? CodeTool(workspace: workspace!, logger: logger)
          : null,
      customPrompt: customPrompt.trim(),
    );
    if (parent != null) child.inheritFromParent(parent, mode: inheritMode);
    master.registerSubAgent(child);
    _customAgents.add(child);
    _saveCustomAgents();
    logger.info('agent',
        'created sub agent $aid role=$role inherit=$inheritMode from=${parent?.id}');
    _safeNotify();
    return null;
  }

  /// 编辑动态子 Agent 的职责描述/额外提示词；返回 null 表示成功。
  Future<String?> updateSubAgent({
    required String id,
    required String description,
    String customPrompt = '',
  }) async {
    final String aid = id.trim();
    final String desc = description.trim();
    if (desc.isEmpty) return '请填写职责描述';
    if (isRemote) {
      try {
        final Map<String, dynamic> r =
            await _remote!.updateAgent(<String, dynamic>{
          'id': aid,
          'description': desc,
          'custom_prompt': customPrompt.trim(),
        });
        if (r['ok'] != true)
          return (r['message'] ?? r['error'] ?? '保存失败').toString();
        await _reloadRemoteAgents();
        return null;
      } catch (e) {
        return e.toString();
      }
    }
    final int idx = _customAgents.indexWhere((SubAgent a) => a.id == aid);
    if (idx < 0) return '内置子 Agent 不支持在桌面端编辑';
    final SubAgent next = _customAgents[idx].copyWith(
      description: desc,
      customPrompt: customPrompt.trim(),
    );
    _customAgents[idx] = next;
    final bool coding = next.role == 'code' || next.role == 'review';
    if (workspace != null && coding) {
      next.rebindCodeTool(CodeTool(workspace: workspace!, logger: logger));
    }
    master.registerSubAgent(next);
    _saveCustomAgents();
    logger.info('agent', 'updated sub agent $aid');
    _safeNotify();
    return null;
  }

  /// 删除一个动态子 Agent；返回 null 表示成功，否则返回错误提示。
  Future<String?> deleteSubAgent(String id) async {
    if (master.subAgents.length <= 1) return '至少保留一个子 Agent';
    if (isRemote) {
      try {
        final Map<String, dynamic> r = await _remote!.deleteAgent(id);
        if (r['ok'] != true)
          return (r['message'] ?? r['error'] ?? '删除失败').toString();
        await _reloadRemoteAgents();
        return null;
      } catch (e) {
        return e.toString();
      }
    }
    _customAgents.removeWhere((SubAgent a) => a.id == id);
    final bool removed = master.removeSubAgent(id);
    if (!removed) return '子 Agent 不存在';
    _saveCustomAgents();
    _safeNotify();
    return null;
  }

  void _applyRemoteModels() {
    models.loadFromJsonString('[]');
    for (final Map<String, dynamic> m in remoteModelsJson) {
      try {
        final ModelConfig cfg = ModelConfig.fromJson(m);
        if (cfg.id.isEmpty) continue;
        models.register(ModelConfig(
          id: cfg.id,
          name: cfg.name,
          baseUrl: cfg.baseUrl,
          apiKeyRef: 'remote/${cfg.id}/key',
          modelId: cfg.modelId,
          temperature: cfg.temperature,
          maxTokens: cfg.maxTokens,
          timeout: cfg.timeout,
          maxRetries: cfg.maxRetries,
        ));
      } catch (_) {
        continue;
      }
    }
  }

  Future<void> _reloadRemoteModels() async {
    final RemoteClient? c = _remote;
    if (c == null || !remoteConnected) return;
    final Map<String, dynamic> modelsResp = await c.getJson('/api/models');
    remoteModelsJson = ((modelsResp['models'] as List?) ?? <dynamic>[])
        .whereType<Map>()
        .map((Map e) => Map<String, dynamic>.from(e))
        .toList(growable: false);
    _applyRemoteModels();
  }

  /// 断开远程服务，恢复本地工作区模式。
  Future<void> disconnectRemote() async {
    _remote?.close();
    _remote = null;
    remoteMode = false;
    remoteConnected = false;
    remoteError = '';
    _remoteTasks = <Task>[];
    _remotePending = null;
    _remotePolling = false;
    _remoteJobId = null;
    busy = false;
    master.roleAssignments.clear();
    if (ready && workspace != null) _registerAgents();
    if (_modelsFile != null) models.loadFromFile(_modelsFile!);
    try {
      final File f = _remoteConfigFile ?? _remoteJsonFile();
      f.writeAsStringSync(jsonEncode(<String, dynamic>{
        'url': remoteUrl,
        'active': false,
      }));
    } catch (_) {}
    logger.info('remote', '已断开，切回本地模式');
    _safeNotify();
  }

  Future<void> refreshRemotePlugins() async {
    final RemoteClient? c = _remote;
    if (c == null || !isRemote) return;
    try {
      final Map<String, dynamic> toolsResp = await c.tools();
      final Map<String, dynamic> pluginsResp = await c.plugins();
      remoteTools = ((toolsResp['tools'] as List?) ?? <dynamic>[])
          .whereType<Map>()
          .map((Map e) => Map<String, dynamic>.from(e))
          .toList(growable: false);
      remotePlugins = ((pluginsResp['plugins'] as List?) ?? <dynamic>[])
          .whereType<Map>()
          .map((Map e) => Map<String, dynamic>.from(e))
          .toList(growable: false);
      _safeNotify();
    } catch (e) {
      remoteError = '刷新失败：$e';
      _safeNotify();
    }
  }

  // ── 远端需求执行（异步任务 + 轮询） ─────────────────────────────

  Future<void> _submitRemote(String text,
      {bool planMode = false,
      bool autoApply = false,
      List<ChatMessage> history = const <ChatMessage>[],
      List<String> attachments = const <String>[]}) async {
    turns.add(ChatTurn(role: 'user', text: text, attachments: attachments));
    busy = true;
    _remoteTasks = <Task>[];
    final ChatTurn pending =
        ChatTurn(role: 'ai', title: 'ForgeAI · 执行中', text: '正在提交到远端…');
    _remotePending = pending;
    turns.add(pending);
    logger.info('remote', '提交需求到 $remoteHost');
    _safeNotify();
    try {
      final Map<String, dynamic> r = await _remote!.submitRequirement(
        text,
        planMode: planMode,
        autoApply: autoApply,
        attachments: attachments,
        history: history
            .map((ChatMessage m) =>
                <String, String>{'role': m.role, 'content': m.content})
            .toList(growable: false),
      );
      if (r['status'] == 202 && r['job_id'] != null) {
        _remoteJobId = r['job_id'].toString();
      } else if (r['ok'] == true && r['id'] != null) {
        _remoteJobId = r['id'].toString();
        _applyRemoteJob(r, finalPass: true);
        return;
      } else {
        throw RemoteException(
            (r['message'] ?? r['error'] ?? '提交失败').toString());
      }
      _remotePolling = true;
      while (_remotePolling && !_disposed) {
        final Map<String, dynamic> j = await _remote!.job(_remoteJobId!);
        if (!_disposed && j['ok'] != true) {
          throw RemoteException(
              (j['message'] ?? j['error'] ?? '查询任务失败').toString());
        }
        final String state = (j['state'] ?? '').toString();
        _applyRemoteJob(j, finalPass: state != 'running');
        if (state != 'running') break;
        await Future<void>.delayed(const Duration(milliseconds: 900));
      }
    } catch (e) {
      _removeRemotePending();
      turns.add(ChatTurn(
          role: 'system', title: '执行失败', text: e.toString(), error: true));
      busy = false;
      _remotePolling = false;
      _safeNotify();
    }
  }

  void _removeRemotePending() {
    if (_remotePending != null) {
      turns.remove(_remotePending);
      _remotePending = null;
    }
  }

  void _applyRemoteJob(Map<String, dynamic> j, {required bool finalPass}) {
    final Object? plan = j['plan'];
    if (plan is Map) lastPlan = Map<String, dynamic>.from(plan);
    final Object? acts = j['activities'];
    if (acts is List) {
      taskActivities
        ..clear()
        ..addAll(
            acts.whereType<Map>().map((Map m) => Map<String, dynamic>.from(m)));
    }

    final List<Task> mapped = <Task>[];
    final List<dynamic> rawTasks = (j['tasks'] as List?) ?? <dynamic>[];
    final Map<String, String> titleById = <String, String>{};
    for (final Object? raw in rawTasks) {
      if (raw is! Map) continue;
      final String id = (raw['id'] ?? '').toString();
      final String title = (raw['title'] ?? id).toString();
      titleById[id] = title;
      final Task t = Task(
        id: id,
        title: title,
        description: (raw['description'] ?? '').toString(),
        role: (raw['role'] ?? '').toString(),
        dependsOn: ((raw['depends_on'] as List?) ?? <dynamic>[])
            .map((dynamic e) => e.toString())
            .toList(growable: false),
      );
      t.state = (raw['state'] ?? 'pending').toString();
      t.error = raw['error']?.toString();
      mapped.add(t);
    }
    _remoteTasks = mapped;

    if (!finalPass && _remotePending != null) {
      final int done = mapped.where((Task t) => t.state == 'done').length;
      final StringBuffer sb = StringBuffer();
      if (mapped.isEmpty) {
        sb.write('正在规划任务…');
      } else {
        sb.write('正在执行 $done/${mapped.length} 个任务\n');
        for (final Task t in mapped) {
          final String mark = t.state == 'done'
              ? '✓'
              : t.state == 'failed'
                  ? '✗'
                  : t.state == 'running'
                      ? '▸'
                      : '·';
          sb.write('\n- $mark ${t.title}（${t.role} · ${t.state}）');
        }
      }
      _remotePending!.text = sb.toString();
      _safeNotify();
      return;
    }
    if (!finalPass) return;

    _removeRemotePending();
    final String state = (j['state'] ?? '').toString();
    if (state == 'cancelled') {
      turns.add(ChatTurn(role: 'system', title: '已取消', text: '任务已取消。'));
    } else if (state == 'failed') {
      turns.add(ChatTurn(
          role: 'system',
          title: '执行失败',
          text: (j['error'] ?? '未知错误').toString(),
          error: true));
    } else {
      final Object? results = j['results'];
      int produced = 0;
      if (results is Map && results.isNotEmpty) {
        // 按任务顺序输出；未在 tasks 中的结果排在后面。
        final List<String> ids = <String>[
          ...mapped.map((Task t) => t.id).where(results.containsKey),
          ...results.keys
              .map((dynamic k) => k.toString())
              .where((String k) => !mapped.any((Task t) => t.id == k)),
        ];
        for (final String id in ids) {
          final Object? rr = results[id];
          if (rr is! Map) continue;
          final Map<String, dynamic> r = Map<String, dynamic>.from(rr);
          final Map<String, dynamic> out = r['output'] is Map
              ? Map<String, dynamic>.from(r['output'] as Map)
              : <String, dynamic>{};
          final String text = (out['model_output'] ?? '').toString().trim();
          final List<String> files = <String>[];
          final Object? applied = r['applied'] ?? out['applied'];
          if (applied is Map && applied['edits'] is List) {
            for (final Object? e in applied['edits'] as List) {
              if (e is Map && e['ok'] == true && e['path'] != null) {
                files.add(e['path'].toString());
                _recordChange(e['path'].toString(),
                    ((e['diff'] as List?) ?? <dynamic>[]).length);
              }
            }
          }
          final Object? toolOut = out['tool_output'];
          if (toolOut is Map && toolOut['tools_used'] is List) {
            for (final Object? t in toolOut['tools_used'] as List) {
              if (t is Map &&
                  t['ok'] == true &&
                  (t['name'] == 'fs.write' || t['name'] == 'fs.create')) {
                final Object? res = t['result'];
                if (res is Map && res['path'] != null) {
                  files.add(res['path'].toString());
                  _recordChange(res['path'].toString(),
                      (res['diff_lines'] as num?)?.toInt() ?? 0);
                }
              }
            }
          }
          final String title = titleById[id] ?? id;
          final String rState = (r['state'] ?? 'done').toString();
          if (r['error'] != null) {
            turns.add(ChatTurn(
                role: 'system',
                title: '$title 执行失败',
                text: r['error'].toString(),
                error: true,
                files: files));
          } else {
            turns.add(ChatTurn(
              role: 'ai',
              title: '$title · $rState',
              text: text.isEmpty ? (files.isEmpty ? '已完成' : '已写入文件') : text,
              files: files,
            ));
          }
          produced++;
        }
      }
      if (produced == 0) {
        turns.add(ChatTurn(role: 'ai', title: 'ForgeAI', text: '需求已执行完成。'));
      }
    }
    busy = false;
    _remotePolling = false;
    _remoteJobId = null;
    logger.info('remote', '任务结束：$state');
    _safeNotify();
  }

  // ── 统一文件操作（本地 Workspace / 远程 API 双后端） ────────────

  Future<List<Map<String, dynamic>>> fsList(String dir) async {
    if (isRemote) return _remote!.listFiles(dir);
    final Workspace? ws = workspace;
    if (ws == null) return <Map<String, dynamic>>[];
    final List<FileSystemEntity> entries = ws.repo.list(dir);
    entries.sort((FileSystemEntity a, FileSystemEntity b) {
      final bool da = a is Directory;
      final bool db = b is Directory;
      if (da != db) return da ? -1 : 1;
      return a.path.compareTo(b.path);
    });
    return entries.map((FileSystemEntity e) {
      final String name = e.path.replaceAll('\\', '/').split('/').last;
      final String rel = dir.isEmpty ? name : '$dir/$name';
      return <String, dynamic>{
        'name': name,
        'path': rel,
        'is_dir': e is Directory
      };
    }).toList(growable: false);
  }

  Future<String> fsRead(String path) async {
    if (isRemote) return _remote!.readFile(path);
    final Workspace? ws = workspace;
    if (ws == null) throw StateError('请先打开项目');
    return ws.repo.read(path);
  }

  /// 写文件：本地/远程覆盖已有文件都必须经过确认弹窗。
  Future<void> fsWrite(String path, String content) async {
    if (isRemote) {
      Map<String, dynamic> r = await _remote!.writeFile(path, content);
      if (r['status'] == 409 && r['confirm_token'] != null) {
        final String detail = (r['message'] ?? '覆盖已有文件: $path').toString();
        final Future<bool> Function(String, String, String)? cb = confirmDialog;
        final bool ok =
            cb == null ? false : await cb(path, 'overwrite', detail);
        if (!ok) throw RemoteException('覆盖文件未获用户确认: $path');
        r = await _remote!.confirmFile(r['confirm_token'].toString());
        if (r['ok'] != true) {
          throw RemoteException(
              (r['message'] ?? r['error'] ?? '确认失败').toString());
        }
        return;
      }
      if (r['ok'] != true) {
        throw RemoteException(
            (r['message'] ?? r['error'] ?? '保存失败').toString());
      }
      return;
    }
    final Workspace? ws = workspace;
    if (ws == null) throw StateError('请先打开项目');
    // confirmed 默认 false：覆盖已有文件时走 requestConfirm → UI 弹窗确认。
    await ws.writeFile(path, content, reason: 'ui-edit');
    _safeNotify();
  }

  Future<void> fsCreate(String path) async {
    if (isRemote) {
      await _remote!.createFile(path);
      return;
    }
    final Workspace? ws = workspace;
    if (ws == null) throw StateError('请先打开项目');
    ws.createFile(path, '');
    _safeNotify();
  }

  Future<String?> fsUndo(String path) async {
    if (isRemote) {
      final Map<String, dynamic> r = await _remote!.undo(path);
      if (r['ok'] != true) return null;
      return r['restored'] == true ? '' : null;
    }
    final String? content = workspace?.undo(path);
    _safeNotify();
    return content;
  }

  Future<List<Map<String, dynamic>>> fsHistory(String path) async {
    if (isRemote) return _remote!.history(path);
    return workspace?.history(path) ?? <Map<String, dynamic>>[];
  }

  Future<List<Map<String, dynamic>>> fsDiff(String before, String after) async {
    if (isRemote) return _remote!.diff(before, after);
    final Workspace? ws = workspace;
    if (ws == null) return <Map<String, dynamic>>[];
    return ws.diffText(before, after);
  }

  /// 插件列表安装与生命周期（简单封装）。
  PluginState installPlugin(String manifestJson) {
    final PluginState s = pluginManager.install(manifestJson);
    _safeNotify();
    return s;
  }

  void authorizePlugin(String id, Iterable<String> granted) {
    pluginManager.authorize(id, granted);
    _safeNotify();
  }

  Future<PluginLoadResult?> loadPlugin(String id, String entry) async {
    final PluginLoadResult r = await pluginRunner.load(id, entry);
    _safeNotify();
    return r;
  }

  void disablePlugin(String id) {
    pluginManager.disable(id);
    promptHooks.unregister(id);
    _safeNotify();
  }

  Future<void> unloadPlugin(String id) async {
    await pluginRunner.unload(id);
    toolRegistry.unregister(id);
    promptHooks.unregister(id);
    _safeNotify();
  }

  /// 插件权限：从 manifest 里读取声明列表（用于 UI 授权按钮）。
  List<String> pluginPermissions(String id) {
    final PluginState? s = pluginManager.get(id);
    if (s == null) return const <String>[];
    return s.manifest.permissions
        .map((Permission perm) => perm.wireName)
        .toList();
  }
}
