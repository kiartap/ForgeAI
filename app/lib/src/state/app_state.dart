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
    await master.execute(AgentTask(
      id: 'req-${DateTime.now().millisecondsSinceEpoch}',
      title: '用户需求',
      description: requirement,
      role: 'master',
    ));
    notifyListeners();
  }

  List<Task> get tasks => master.queue.tasks;

  List<SubAgent> get subAgents => master.subAgents;

  void assignAgent(String role, String agentId) {
    master.roleAssignments[role] = agentId;
    notifyListeners();
  }
}
