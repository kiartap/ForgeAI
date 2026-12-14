import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:forgeai_core/forgeai_core.dart';

/// Global app state bridging the Flutter UI and the forgeai_core engine.
class AppState extends ChangeNotifier {
  final MessageBus bus = MessageBus();
  final TaskQueue queue = TaskQueue();
  final ModelManager models = ModelManager();
  final List<AgentMessage> messages = [];
  final List<String> logLines = [];
  final List<Task> tasks = [];

  StreamSubscription<AgentMessage>? _sub;
  bool _initialized = false;

  String? projectRoot;
  MasterAgent? master;
  PermissionPolicy policy = PermissionPolicy();

  void init() {
    if (_initialized) return;
    _initialized = true;
    _sub = bus.subscribeAll().listen((msg) {
      messages.add(msg);
      logLines.add('[${msg.timestamp.toIso8601String()}] ${msg.agentId} ${msg.type.name} ${msg.state.name}');
      if (logLines.length > 500) logLines.removeAt(0);
      notifyListeners();
    });
  }

  /// Create or open a project directory.
  void setProject(String root) {
    projectRoot = root;
    notifyListeners();
  }

  /// Add an OpenAI-compatible model config (2.3).
  void addModel(ModelConfig config) {
    models.addConfig(config);
    notifyListeners();
  }

  /// Create the master agent bound to a model config.
  void createMaster(String modelConfigId) {
    master = MasterAgent(
      id: 'master',
      bus: bus,
      models: models,
      modelConfigId: modelConfigId,
      queue: queue,
    );
    notifyListeners();
  }

  /// Submit a requirement: master plans and materializes tasks (2.1).
  Future<void> submitRequirement(String requirement) async {
    init();
    final m = master;
    if (m == null) {
      logLines.add('error: no master agent - configure a model first');
      notifyListeners();
      return;
    }
    try {
      final plan = await m.plan(requirement);
      final materialized = m.materialize(plan);
      tasks.addAll(materialized);
      notifyListeners();
    } catch (e) {
      logLines.add('plan failed: $e');
      notifyListeners();
    }
  }

  /// Run the task queue with a pool of sub agents (auto dispatch).
  Future<void> runQueue() async {
    final m = master;
    if (m == null) return;
    final registry = ToolRegistry();
    if (projectRoot != null) {
      for (final t in BuiltinTools.create(projectRoot: projectRoot!)) {
        registry.register(t);
      }
    }
    final agents = <String, SubAgent>{};
    Task? t;
    while ((t = queue.next()) != null) {
      final role = t.assignee ?? 'code';
      final agent = agents.putIfAbsent(role, () => SubAgent(
            id: '$role-${agents.length}',
            role: role,
            bus: bus,
            tools: registry,
          ));
      await m.dispatch(t, agent);
    }
    notifyListeners();
  }

  @override
  void dispose() {
    _sub?.cancel();
    bus.dispose();
    models.dispose();
    super.dispose();
  }
}