/// 应用状态：聚合项目、模型、Agent、任务、日志、插件与密钥持久化。
///
/// 修复要点：
///  - 模型 API Key 使用 DiskSecretStore（ChaCha20-Poly1305）持久化，重启不丢；
///  - Workspace 注入二次确认回调（覆盖/删除弹窗确认）；
///  - 注册宿主内置工具，所有角色子 Agent 拥有真实执行能力；
///  - 插件 Host / Runner / 工具注册中心在桌面端完成装配；
///  - 模型配置持久化到数据目录 models.json（只存 apiKeyRef，不存明文）。

import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:forgeai_core/forgeai_core.dart';

/// 对话流中的一条消息。
class ChatTurn {
  final String role; // user | ai | system
  String title;
  String text;
  bool error;
  List<String> files;
  final DateTime time;

  ChatTurn({
    required this.role,
    this.title = '',
    this.text = '',
    this.error = false,
    List<String>? files,
    DateTime? time,
  })  : files = files ?? <String>[],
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
  PluginManager pluginManager = PluginManager();
  late PluginHost pluginHost;
  late PluginRunner pluginRunner;

  SecretStore? secrets;
  File? _modelsFile;
  bool ready = false;
  String initError = '';

  Workspace? workspace;

  /// UI 注入：危险操作确认弹窗（覆盖/删除）。
  Future<bool> Function(String path, String op, String detail)? confirmDialog;

  final List<AgentMessage> messages = <AgentMessage>[];
  final List<ChatTurn> turns = <ChatTurn>[];
  final List<Map<String, dynamic>> changeLog = <Map<String, dynamic>>[];
  Map<String, dynamic>? lastPlan;
  bool busy = false;

  ServerConfig headlessConfig = ServerConfig();
  bool headlessRunning = false;
  String? headlessTokenHint;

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

      // 3) 主控 Agent。
      master = MasterAgent(
        id: 'master',
        bus: bus,
        models: models,
        queue: TaskQueue(),
        logger: logger,
        modelConfigId: 'default',
      );

      // 4) 工具注册中心 + 插件装配（桌面端插件能力）。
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
          return resp.result;
        },
        hasPermission: (String pluginId, String permission) =>
            pluginManager.hasPermission(pluginId, permission),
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
      master.attachToolRegistry(toolRegistry);

      // 5) 事件订阅：消息、计划、结果、错误 → 对话流/改动记录。
      bus.subscribe('all').listen(_onMessage);

      // 6) 注册全部角色子 Agent。
      _registerAgents();

      // 7) 默认项目（应用目录下 workspace）。
      _ensureDefaultProject();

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
    super.dispose();
  }

  void _safeNotify() {
    if (!_disposed) notifyListeners();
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
  }

  /// 注册全部角色子 Agent：全部绑定 default 模型并注入内置工具；
  /// code/review 额外绑定 CodeTool（文本文件块落盘，自动快照）。
  void _registerAgents() {
    final CodeTool? codeTool =
        workspace == null ? null : CodeTool(workspace: workspace!, logger: logger);
    const List<String> roles = <String>[
      'code',
      'review',
      'search',
      'terminal',
      'build',
      'test'
    ];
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
    if (m.type == MessageType.status && payload['stream'] == true) {
      // 流式预览：更新最后一条 ai 气泡。
      final String preview = (payload['preview'] ?? '').toString();
      if (preview.isNotEmpty) {
        _upsertStreamingTurn(preview);
      }
      return;
    }
    if (m.type == MessageType.result) {
      final String text =
          (payload['model_output'] ?? '').toString().trim();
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
  void openProject({required String id, required String name, required String root}) {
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

  /// 提交需求：后台执行，不阻塞 UI；期间可取消。
  Future<void> submitRequirement(String requirement) async {
    final String text = requirement.trim();
    if (text.isEmpty || busy) return;
    turns.add(ChatTurn(role: 'user', text: text));
    busy = true;
    _safeNotify();
    try {
      final AgentResult r = await master.execute(AgentTask(
        id: 'req-${DateTime.now().millisecondsSinceEpoch}',
        title: '用户需求',
        description: text,
        role: 'master',
      ));
      if (r.state == TaskState.cancelled) {
        turns.add(ChatTurn(
            role: 'system', title: '已取消', text: '任务已取消。'));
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
      _safeNotify();
    }
  }

  Future<void> cancelAll() async {
    master.queue.cancelAll();
    _safeNotify();
  }

  void clearConversation() {
    turns.clear();
    lastPlan = null;
    changeLog.clear();
    _safeNotify();
  }

  /// 保存模型配置并持久化（Key 加密存入磁盘密钥库）。
  Future<void> saveModel({
    required String baseUrl,
    required String modelId,
    required String apiKey,
  }) async {
    await models.configure(
      id: 'default',
      name: '默认模型',
      baseUrl: baseUrl,
      modelId: modelId,
      apiKey: apiKey,
    );
    if (_modelsFile != null) models.saveToFile(_modelsFile!);
    _safeNotify();
  }

  Future<bool> testModel() async {
    final ModelConfig? cfg = models.get('default');
    if (cfg == null) return false;
    return models.client.testConnection(cfg);
  }

  /// 工作区文件操作（供 UI 面板使用）。
  Workspace? get ws => workspace;

  Future<String?> undoFile(String path) async {
    final String? content = workspace?.undo(path);
    _safeNotify();
    return content;
  }

  List<Task> get tasks => master.queue.tasks;

  List<SubAgent> get subAgents => master.subAgents;

  void assignAgent(String role, String agentId) {
    master.roleAssignments[role] = agentId;
    _safeNotify();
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
    if (ok && run && (action == 'resume' || action == 'retry' || action == 'rerun')) {
      unawaited(master.runQueue().then((_) => _safeNotify()));
    }
    logger.info('ui', '$action $id -> $ok');
    _safeNotify();
    return ok;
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
    _safeNotify();
  }

  Future<void> unloadPlugin(String id) async {
    await pluginRunner.unload(id);
    _safeNotify();
  }

  /// 插件权限：从 manifest 里读取声明列表（用于 UI 授权按钮）。
  List<String> pluginPermissions(String id) {
    final PluginState? s = pluginManager.get(id);
    if (s == null) return const <String>[];
    return s.manifest.permissions.map((Permission perm) => perm.wireName).toList();
  }
}