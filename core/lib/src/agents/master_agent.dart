import 'dart:convert';

import '../agents/agent.dart';
import '../bus/message_bus.dart';
import '../models/model_manager.dart';
import '../rpc/message_schema.dart';
import '../tasks/task.dart';
import '../tasks/task_queue.dart';

/// Master agent: understands requirements, splits work, dispatches tasks,
/// aggregates results and handles failures (2.1).
class MasterAgent extends Agent {
  final ModelManager models;
  final String modelConfigId;
  final TaskQueue queue;

  MasterAgent({
    required super.id,
    required super.bus,
    required this.models,
    required this.modelConfigId,
    required this.queue,
  }) : super(role: 'master');

  /// Ask the model to split a requirement into a plan of tasks.
  Future<Plan> plan(String requirement, {Map<String, Object?> context = const {}}) async {
    final client = models.client(modelConfigId);
    emit(MessageType.plan, TaskState.pending, 'plan-${DateTime.now().microsecondsSinceEpoch}');

    final system = '''
You are the master agent of ForgeAI, an AI coding tool. Split the user requirement
into concrete tasks. Respond ONLY with JSON: {"tasks":[{"title": "...", "description": "...", "role": "code|review|search|command|analysis|test", "depends_on": [indexes]}]}
Roles: code (write code), review (review diffs), search (find files), command (run shell), analysis (error analysis), test (run tests).
''';

    final content = await client.chat([
      {'role': 'system', 'content': system},
      {'role': 'user', 'content': 'Requirement: $requirement\nContext: ${jsonEncode(context)}'},
    ]);

    return parsePlan(content);
  }

  /// Parse model output into a [Plan]; falls back to a single-task plan on
  /// malformed output so the pipeline never stalls silently.
  Plan parsePlan(String content) {
    try {
      final start = content.indexOf('{');
      final end = content.lastIndexOf('}');
      if (start >= 0 && end > start) {
        final obj = jsonDecode(content.substring(start, end + 1)) as Map<String, Object?>;
        final rawTasks = obj['tasks'] as List? ?? const [];
        final tasks = <PlanTask>[];
        var i = 0;
        for (final raw in rawTasks) {
          final m = Map<String, Object?>.from(raw as Map);
          tasks.add(PlanTask(
            title: m['title']?.toString() ?? 'task $i',
            description: m['description']?.toString() ?? '',
            role: m['role']?.toString() ?? 'code',
            dependsOn: (m['depends_on'] as List? ?? const [])
                .map((e) => (e as num).toInt())
                .toList(),
          ));
          i++;
        }
        if (tasks.isNotEmpty) return Plan(tasks);
      }
    } catch (_) {/* fall through */}
    return Plan([PlanTask(title: requirement, description: requirement, role: 'code')]);
  }

  /// Turn a plan into concrete [Task]s and load the queue.
  List<Task> materialize(Plan plan, {String? parentTaskId}) {
    final tasks = <Task>[];
    for (var i = 0; i < plan.tasks.length; i++) {
      final pt = plan.tasks[i];
      final id = parentTaskId != null ? '$parentTaskId.t$i' : 't$i';
      tasks.add(Task(
        id: id,
        parentId: parentTaskId,
        title: pt.title,
        description: pt.description,
        dependsOn: pt.dependsOn.map((d) => parentTaskId != null ? '$parentTaskId.t$d' : 't$d').toList(),
        assignee: pt.role,
      ));
    }
    queue.addAll(tasks);
    return tasks;
  }

  /// Dispatch a task to a sub agent (manual or auto assignment).
  Future<Object?> dispatch(Task task, Agent target) async {
    emit(MessageType.dispatch, TaskState.running, task.id,
        parentTaskId: task.parentId,
        payload: {'assignee': target.id, 'role': target.role});
    try {
      task.start();
      final result = await target.execute(task);
      task.complete(result);
      queue.complete(task);
      return result;
    } catch (e) {
      task.fail('$e');
      emit(MessageType.error, TaskState.failed, task.id,
          parentTaskId: task.parentId, payload: {'error': '$e'});
      return null;
    }
  }

  /// Retry a failed task (2.1: retry/rollback support).
  Future<Object?> retry(Task task, Agent target) async {
    task.retries++;
    task.state = TaskState.pending;
    queue.retry(task);
    return dispatch(task, target);
  }

  @override
  Future<Object?> execute(Task task) async {
    // Master itself executes a high-level requirement task: plan + run all.
    final plan = await plan(task.description);
    final subtasks = materialize(plan, parentTaskId: task.id);
    return {'plan': plan.tasks.map((t) => t.title).toList(), 'subtasks': subtasks.map((t) => t.id).toList()};
  }
}

class PlanTask {
  final String title;
  final String description;
  final String role;
  final List<int> dependsOn;
  PlanTask({required this.title, required this.description, required this.role, this.dependsOn = const []});
}

class Plan {
  final List<PlanTask> tasks;
  Plan(this.tasks);
}