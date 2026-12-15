/// 应用状态：聚合项目、模型、Agent、任务、日志与无头服务配置。

import 'package:flutter/foundation.dart';
import 'package:forgeai_core/forgeai_core.dart';

class AppState with ChangeNotifier {
  final MessageBus bus = MessageBus();
  final Logger logger = Logger();
  final ProjectManager projects;
  final ModelManager models = ModelManager();
  late final MasterAgent master;
  final List<AgentMessage> messages = <AgentMessage>[];

  ServerConfig headlessConfig = ServerConfig();
  bool headlessRunning = false;
  String? headlessTokenHint;

  AppState() : projects = ProjectManager(logger: Logger()) {
    master = MasterAgent(
      id: 'master',
      bus: bus,
      models: models,
      queue: TaskQueue(),
      logger: logger,
    );
    bus.subscribe('all').listen((AgentMessage m) {
      messages.add(m);
      notifyListeners();
    });
  }

  /// 注册默认子 Agent（编码/审查/检索/命令/测试）。
  void bootstrapAgents() {
    final List<String> roles = <String>['code', 'review', 'search', 'terminal', 'build', 'test'];
    for (final String role in roles) {
      master.registerSubAgent(SubAgent(
        id: 'sub-$role',
        role: role,
        description: '负责 $role 任务',
        bus: bus,
        models: models,
        logger: logger,
      ));
    }
    notifyListeners();
  }

  void createProject({required String id, required String name, required String root}) {
    projects.create(id: id, name: name, rootPath: root);
    notifyListeners();
  }

  Future<void> submitRequirement(String requirement) async {
    _prepareCodingAgents();
    await master.execute(AgentTask(
      id: 'req-${DateTime.now().millisecondsSinceEpoch}',
      title: '用户需求',
      description: requirement,
      role: 'master',
    ));
    notifyListeners();
  }

  /// 若有活动项目，为 code/review 子 Agent 注入绑定到当前项目的代码工具与模型，
  /// 使"提交需求 → 写文件"在桌面端同样成立。
  void _prepareCodingAgents() {
    final Project? project = projects.active;
    if (project == null) return;
    final Workspace workspace = Workspace(
      project: project,
      policy: PermissionPolicy()..grant(Permission.read)..grant(Permission.write),
      logger: logger,
    );
    final CodeTool codeTool = CodeTool(workspace: workspace, logger: logger);
    for (final String role in const <String>['code', 'review']) {
      master.registerSubAgent(SubAgent(
        id: 'sub-$role',
        role: role,
        description: '负责 $role：读写工作区文件',
        bus: bus,
        models: models,
        logger: logger,
        modelConfigId: 'default',
        codeTool: codeTool,
        targetPath: 'generated_output.txt',
      ));
    }
  }

  List<Task> get tasks => master.queue.tasks;

  /// 单任务控制：pause / resume / cancel / retry / rerun。
  /// resume/retry/rerun 后按需重跑队列，使任务真正重新执行。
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
      await master.runQueue();
    }
    logger.info('ui', '$action $id -> $ok');
    notifyListeners();
    return ok;
  }

  List<SubAgent> get subAgents => master.subAgents;

  void assignAgent(String role, String agentId) {
    master.roleAssignments[role] = agentId;
    notifyListeners();
  }
}
