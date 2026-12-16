/// 主控 Agent。
///
/// 职责：理解需求 → 拆分任务 → 安排依赖 → 派发 → 汇总结果 → 处理失败。
/// 默认按任务类型和模型能力自动分配子 Agent；用户可在设置中覆盖分配。
///
/// 调度语义：
///  - [runQueue] 单飞（single-flight）：同一时刻只有一个队列执行循环，
///    重复调用返回同一个 Future，避免重复/并发调度；
///  - 每个任务通过 [Task.control] 获得暂停检查点与取消令牌，运行中的任务
///    可以在下一个检查点被暂停/继续，取消会中止进行中的模型请求与命令。

import 'dart:async';
import 'dart:convert';

import 'agent.dart';
import 'sub_agent.dart';
import '../bus/message_bus.dart';
import '../models/model_manager.dart';
import '../plugins/agent_tool_registry.dart';
import '../rpc/message_schema.dart';
import '../runtime/cancellation.dart';
import '../tasks/task.dart';
import '../tasks/task_queue.dart';
import '../tools/logger.dart';

/// 解析后的执行计划。
class Plan {
  final List<PlanItem> tasks;
  Plan(this.tasks);

  Map<String, dynamic> toJson() => <String, dynamic>{
        'tasks': tasks.map((PlanItem t) => t.toJson()).toList(),
      };
}

class PlanItem {
  final String title;
  final String description;
  final String role;
  final List<int> dependsOn;

  const PlanItem({
    required this.title,
    required this.description,
    required this.role,
    this.dependsOn = const <int>[],
  });

  Map<String, dynamic> toJson() => <String, dynamic>{
        'title': title,
        'description': description,
        'role': role,
        'depends_on': dependsOn,
      };
}

class MasterAgent extends Agent {
  final ModelManager models;
  final String? modelConfigId;
  final TaskQueue queue;
  final Logger logger;
  final Map<String, SubAgent> _subAgents = <String, SubAgent>{};

  /// 用户覆盖的角色→子 Agent 分配（role -> subAgentId）。
  final Map<String, String> roleAssignments = <String, String>{};

  /// 插件/内置工具注册中心：装配后自动注入给所有子 Agent。
  AgentToolRegistry? toolRegistry;

  Future<Map<String, AgentResult>>? _runFuture;

  /// 注入工具注册中心；对已注册与未来的子 Agent 均生效。
  void attachToolRegistry(AgentToolRegistry registry) {
    toolRegistry = registry;
    for (final SubAgent a in _subAgents.values) {
      a.toolRegistry ??= registry;
    }
  }

  MasterAgent({
    required String id,
    required MessageBus bus,
    required this.models,
    required this.queue,
    required this.logger,
    this.modelConfigId,
  }) : super(
          id: id,
          role: 'master',
          description: '理解需求、拆解任务、安排依赖、派发与汇总',
          modelConfigId: modelConfigId,
          bus: bus,
        );

  void registerSubAgent(SubAgent agent) {
    if (toolRegistry != null) agent.toolRegistry ??= toolRegistry;
    _subAgents[agent.id] = agent;
  }

  /// 清空已注册子 Agent（切换本地/远程连接时重建）。
  void clearSubAgents() => _subAgents.clear();

  List<SubAgent> get subAgents => _subAgents.values.toList(growable: false);

  /// 队列是否正在执行。
  bool get isRunning => _runFuture != null;

  /// 主控执行：先生成计划，再调度队列，汇总结果。
  @override
  Future<AgentResult> execute(AgentTask task,
      {ExecutionControl? control}) async {
    final Stopwatch sw = Stopwatch()..start();
    try {
      await makePlan(task.description);
      final Map<String, AgentResult> results = await runQueue();
      final bool allOk = results.values.every((AgentResult r) => r.ok);
      return AgentResult(
        ok: allOk,
        state: allOk ? TaskState.done : TaskState.failed,
        output: <String, dynamic>{
          'results': results.map(
              (String k, AgentResult v) => MapEntry<String, dynamic>(k, v.output)),
        },
        trace: TaskTrace(elapsed: sw.elapsed, model: modelConfigId),
      );
    } on OperationCancelledException {
      return AgentResult.cancelled(
          trace: TaskTrace(elapsed: sw.elapsed, model: modelConfigId));
    } catch (e) {
      return AgentResult.failure(e.toString(),
          trace: TaskTrace(elapsed: sw.elapsed));
    }
  }

  /// 从模型输出中解析计划 JSON。容错：无法解析时退化为单个 code 任务。
  Plan parsePlan(String raw) {
    try {
      final int start = raw.indexOf('{');
      final int end = raw.lastIndexOf('}');
      if (start >= 0 && end > start) {
        final String jsonText = raw.substring(start, end + 1);
        final Map<String, dynamic> obj = jsonDecode(jsonText) as Map<String, dynamic>;
        final List<dynamic> arr = (obj['tasks'] as List<dynamic>?) ?? <dynamic>[];
        final List<PlanItem> items = <PlanItem>[];
        for (final dynamic e in arr) {
          if (e is! Map) continue;
          final List<int> deps = ((e['depends_on'] as List<dynamic>?) ?? <dynamic>[])
              .map((dynamic d) => (d as num).toInt())
              .toList();
          items.add(PlanItem(
            title: e['title']?.toString() ?? 'task',
            description: e['description']?.toString() ?? '',
            role: e['role']?.toString() ?? 'code',
            dependsOn: deps,
          ));
        }
        if (items.isNotEmpty) return Plan(items);
      }
    } catch (_) {
      // 退化到默认计划
    }
    return Plan(<PlanItem>[
      PlanItem(title: '实现需求', description: raw, role: 'code'),
    ]);
  }

  /// 生成计划：优先调用主控模型，失败则用需求文本退化解析。
  Future<Plan> makePlan(String requirement) async {
    String raw = requirement;
    final String? cid = modelConfigId;
    if (cid != null && models.has(cid)) {
      final String prompt = '把以下需求拆成 JSON 计划：{"tasks":[{"title","description","role","depends_on":[索引]}]}\n\n$requirement';
      try {
        raw = await models.complete(
          cid,
          prompt,
          systemPrompt: '你是任务规划器。只输出 JSON：{"tasks":[{"title","description","role","depends_on":[索引]}]}，不要输出任何解释文字或 Markdown 代码块标记。role 从 code/review/search/terminal/build/test 中选择。',
        );
      } catch (e) {
        logger.warn(id, 'makePlan 模型调用失败，使用需求原文: ${Logger.redact(e.toString())}');
      }
    }
    final Plan plan = parsePlan(raw);

    // 将计划写入任务队列，建立依赖。使用时间戳前缀保证多次提交的 id 唯一。
    final String prefix = 'task-${DateTime.now().microsecondsSinceEpoch}-';
    final List<String> ids = <String>[];
    for (int i = 0; i < plan.tasks.length; i++) {
      ids.add('$prefix$i');
    }
    for (int i = 0; i < plan.tasks.length; i++) {
      final PlanItem item = plan.tasks[i];
      final List<String> deps = item.dependsOn
          .where((int idx) => idx >= 0 && idx < ids.length)
          .map((int idx) => ids[idx])
          .toList();
      queue.add(Task(
        id: ids[i],
        title: item.title,
        description: item.description,
        role: item.role,
        dependsOn: deps,
      ));
    }

    bus.publish(
      id,
      AgentMessage(
        taskId: 'plan',
        agentId: id,
        type: MessageType.plan,
        state: TaskState.pending,
        payload: plan.toJson(),
      ),
    );
    return plan;
  }

  /// 按角色选择子 Agent。优先用户指定，其次角色匹配，最后任意可用。
  SubAgent? _pick(String role) {
    final String? assigned = roleAssignments[role];
    if (assigned != null && _subAgents.containsKey(assigned)) {
      return _subAgents[assigned];
    }
    for (final SubAgent a in _subAgents.values) {
      if (a.role == role) return a;
    }
    if (_subAgents.isNotEmpty) return _subAgents.values.first;
    return null;
  }

  /// 执行整个队列（单飞）：按依赖顺序调度子 Agent，汇总结果，处理失败。
  Future<Map<String, AgentResult>> runQueue() {
    final Future<Map<String, AgentResult>>? existing = _runFuture;
    if (existing != null) return existing;
    late final Future<Map<String, AgentResult>> future;
    future = _runQueueInner().whenComplete(() {
      if (identical(_runFuture, future)) _runFuture = null;
    });
    _runFuture = future;
    return future;
  }

  Future<Map<String, AgentResult>> _runQueueInner() async {
    final Map<String, AgentResult> results = <String, AgentResult>{};
    while (true) {
      final Task? task = queue.next();
      if (task == null) break;
      final SubAgent? agent = _pick(task.role);
      if (agent != null && toolRegistry != null) {
        agent.toolRegistry ??= toolRegistry;
      }
      if (agent == null) {
        task.cancel();
        results[task.id] = AgentResult.failure('no sub agent for ${task.role}');
        continue;
      }
      task.start();
      bus.publish(
        id,
        AgentMessage(
          taskId: task.id,
          parentTaskId: 'plan',
          agentId: agent.id,
          type: MessageType.dispatch,
          state: TaskState.running,
          payload: <String, dynamic>{'title': task.title, 'role': task.role},
        ),
      );
      AgentResult result;
      try {
        result = await agent.execute(
          AgentTask(
            id: task.id,
            parentId: 'plan',
            title: task.title,
            description: task.description,
            role: task.role,
          ),
          control: task.control,
        );
      } on OperationCancelledException {
        if (!task.isTerminal) task.cancel();
        results[task.id] = AgentResult.cancelled();
        continue;
      } catch (e) {
        task.fail(e.toString());
        results[task.id] = AgentResult.failure(e.toString());
        continue;
      }
      if (task.state == TaskState.cancelled ||
          result.state == TaskState.cancelled) {
        if (!task.isTerminal) task.cancel();
        results[task.id] = result;
        continue;
      }
      results[task.id] = result;
      if (result.ok) {
        task.complete(result.output);
      } else {
        task.fail(result.error ?? 'failed');
        if (task.state == TaskState.failed) {
          bus.publish(
            id,
            AgentMessage(
              taskId: task.id,
              agentId: agent.id,
              type: MessageType.error,
              state: task.state,
              payload: <String, dynamic>{'error': result.error},
            ),
          );
        }
      }
    }
    logger.info(id, '队列执行完毕，共 ${results.length} 个任务');
    return results;
  }
}