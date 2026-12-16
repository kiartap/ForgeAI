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
import 'prompt_hooks.dart';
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

/// 计划校验结果：规范化后的计划 + 发现的问题（用于让模型重试）。
class PlanValidationResult {
  final Plan plan;
  final List<String> issues;
  const PlanValidationResult(this.plan, this.issues);

  bool get ok => issues.isEmpty;
}

class PlanItem {
  final String title;
  final String description;
  final String role;

  /// 规划器可选指定具体子 Agent id（专长匹配时），留空则按 role 自动选择。
  final String? agentId;
  final List<int> dependsOn;

  const PlanItem({
    required this.title,
    required this.description,
    required this.role,
    this.agentId,
    this.dependsOn = const <int>[],
  });

  Map<String, dynamic> toJson() => <String, dynamic>{
        'title': title,
        'description': description,
        'role': role,
        if (agentId != null && agentId!.isNotEmpty) 'agent_id': agentId,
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

  /// 提示词钩子注册中心：主控规划提示词与子 Agent 系统提示词均可被插件改写。
  PromptHookRegistry? promptHooks;

  Future<Map<String, AgentResult>>? _runFuture;

  /// 注入工具注册中心；对已注册与未来的子 Agent 均生效。
  void attachToolRegistry(AgentToolRegistry registry) {
    toolRegistry = registry;
    for (final SubAgent a in _subAgents.values) {
      a.toolRegistry ??= registry;
    }
  }

  /// 注入提示词钩子注册中心；对已注册与未来的子 Agent 均生效。
  void attachPromptHooks(PromptHookRegistry registry) {
    promptHooks = registry;
    for (final SubAgent a in _subAgents.values) {
      a.promptHooks ??= registry;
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
    if (promptHooks != null) agent.promptHooks ??= promptHooks;
    _subAgents[agent.id] = agent;
  }

  /// 注销子 Agent，并清理指向它的角色分配。
  bool removeSubAgent(String agentId) {
    final bool removed = _subAgents.remove(agentId) != null;
    if (removed) {
      roleAssignments.removeWhere((String _, String id) => id == agentId);
    }
    return removed;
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
      await makePlan(
        task.description,
        historyContext: (task.context['conversation'] ?? '').toString(),
      );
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

  static const List<String> allowedRoles = <String>[
    'code',
    'review',
    'search',
    'terminal',
    'build',
    'test',
  ];

  static const int maxPlanTasks = 30;

  /// 从模型输出中解析计划 JSON。容错：无法解析时退化为单个 code 任务。
  Plan parsePlan(String raw) {
    return validatePlanText(raw).plan;
  }

  /// 解析并校验/修复计划：
  ///  - 每个任务必须有标题与自包含描述；
  ///  - role 只能是指定集合，非法值归一为 code；
  ///  - depends_on 只保留合法索引、去重、自依赖与环依赖会被移除；
  ///  - [validateAgents] 为 true 时未知 agent_id 会被清除（由宿主按 role 分配）；
  ///  - 任务数量上限 [maxPlanTasks]，空计划退化为单个 code 任务。
  PlanValidationResult validatePlanText(
    String raw, {
    String? fallbackRequirement,
    bool validateAgents = false,
  }) {
    final List<String> issues = <String>[];
    List<PlanItem> parsed = <PlanItem>[];
    final String fallbackDesc =
        (fallbackRequirement ?? raw).trim().isEmpty ? '实现需求' : (fallbackRequirement ?? raw).trim();
    try {
      final int start = raw.indexOf('{');
      final int end = raw.lastIndexOf('}');
      if (start < 0 || end <= start) {
        issues.add('回复不是合法 JSON 计划');
      } else {
        final Object? decoded = jsonDecode(raw.substring(start, end + 1));
        if (decoded is! Map) {
          issues.add('计划顶层必须是 JSON 对象');
        } else {
          final Object? arr = decoded['tasks'];
          if (arr is! List || arr.isEmpty) {
            issues.add('计划缺少非空 tasks 数组');
          } else {
            for (final Object? e in arr) {
              if (e is! Map) {
                issues.add('tasks 中存在非对象项');
                continue;
              }
              final List<int> deps = <int>[];
              final Object? rawDeps = e['depends_on'];
              if (rawDeps is List) {
                for (final Object? d in rawDeps) {
                  if (d is num) {
                    deps.add(d.toInt());
                  } else {
                    issues.add('depends_on 含非数字项');
                  }
                }
              } else if (rawDeps != null) {
                issues.add('depends_on 必须是数组');
              }
              final String? agentId = e['agent_id']?.toString().trim();
              parsed.add(PlanItem(
                title: (e['title'] ?? '').toString().trim(),
                description: (e['description'] ?? '').toString().trim(),
                role: (e['role'] ?? 'code').toString().trim(),
                agentId:
                    (agentId == null || agentId.isEmpty) ? null : agentId,
                dependsOn: deps,
              ));
            }
          }
        }
      }
    } catch (_) {
      issues.add('计划 JSON 解析失败');
    }

    if (parsed.length > maxPlanTasks) {
      issues.add('任务数量超过 $maxPlanTasks 个，已截断');
      parsed = parsed.sublist(0, maxPlanTasks);
    }
    final int n = parsed.length;
    if (n == 0) {
      issues.add('已退化为单个 code 任务');
      return PlanValidationResult(
        Plan(<PlanItem>[
          PlanItem(title: '实现需求', description: fallbackDesc, role: 'code'),
        ]),
        issues,
      );
    }

    final List<String> titles = <String>[];
    final List<String> descriptions = <String>[];
    final List<String> roles = <String>[];
    final List<String?> agentIds = <String?>[];
    final List<List<int>> rawDeps = <List<int>>[];
    for (int i = 0; i < n; i++) {
      final PlanItem item = parsed[i];
      String title = item.title.isEmpty ? '任务 ${i + 1}' : item.title;
      if (item.title.isEmpty) issues.add('任务 $i 缺少 title');
      String desc = item.description.isEmpty ? title : item.description;
      if (item.description.isEmpty) issues.add('任务 $i 缺少 description');
      String role = item.role.trim();
      if (!allowedRoles.contains(role)) {
        issues.add('任务 $i 的 role "$role" 不合法，已改为 code');
        role = 'code';
      }
      String? agentId = item.agentId;
      if (agentId != null &&
          validateAgents &&
          _subAgents.isNotEmpty &&
          !_subAgents.containsKey(agentId)) {
        issues.add('任务 $i 指定的 agent_id "$agentId" 不存在，已清除');
        agentId = null;
      }
      final List<int> cleaned = <int>[];
      for (final int d in item.dependsOn) {
        if (d < 0 || d >= n) {
          issues.add('任务 $i 依赖索引 $d 越界，已移除');
          continue;
        }
        if (cleaned.contains(d)) continue;
        cleaned.add(d);
      }
      titles.add(title);
      descriptions.add(desc);
      roles.add(role);
      agentIds.add(agentId);
      rawDeps.add(cleaned);
    }

    // 依赖顺序清理：先到先得，若新增边会形成环则移除该依赖并记录问题。
    final List<List<int>> deps = List<List<int>>.generate(n, (_) => <int>[]);
    bool reaches(int from, int target) {
      final List<int> stack = <int>[from];
      final Set<int> seen = <int>{};
      while (stack.isNotEmpty) {
        final int cur = stack.removeLast();
        if (cur == target) return true;
        if (!seen.add(cur)) continue;
        stack.addAll(deps[cur]);
      }
      return false;
    }

    for (int i = 0; i < n; i++) {
      for (final int d in rawDeps[i]) {
        if (d == i || reaches(d, i)) {
          issues.add('任务 $i 的依赖 $d 形成环/自依赖，已移除');
          continue;
        }
        deps[i].add(d);
      }
    }

    final List<PlanItem> normalized = <PlanItem>[];
    for (int i = 0; i < n; i++) {
      normalized.add(PlanItem(
        title: titles[i],
        description: descriptions[i],
        role: roles[i],
        agentId: agentIds[i],
        dependsOn: deps[i],
      ));
    }
    return PlanValidationResult(Plan(normalized), issues);
  }

  /// 生成计划：优先调用主控模型；计划不合法时带问题反馈重试一次；
  /// 仍失败则退化为单个 code 任务。
  Future<Plan> makePlan(String requirement, {String historyContext = ''}) async {
    PlanValidationResult result =
        validatePlanText(requirement, fallbackRequirement: requirement);
    final String? cid = modelConfigId;
    if (cid != null && models.has(cid)) {
      final StringBuffer agentsInfo = StringBuffer();
      for (final SubAgent a in _subAgents.values) {
        agentsInfo.writeln('- id=${a.id} role=${a.role}：${a.description}');
      }
      String planSystem = '你是 ForgeAI 的主控规划 Agent。职责：理解用户需求，'
          '把需求拆解为可由子 Agent 独立执行的任务计划。\n'
          '规划规则：\n'
          '1. 每个任务描述必须自包含：写清目标、涉及文件/路径、约束与验收标准，'
          '子 Agent 看不到完整对话，不能只写“按需求修改”之类的空话。\n'
          '2. 能并行/独立验证的步骤拆成多个任务，用 depends_on 指定依赖；'
          '简单需求（含单文件页面/小工具/动画演示）就只拆 1 个 code 任务，'
          '把完整效果与验收标准写进 description，不要拆成零碎片段，也不要过度拆分。\n'
          '2b. description 要保留用户的全部功能与视觉要求，并写明“一次写完整、自测验证”，'
          '避免子 Agent 只交最简骨架或省略细节。\n'
          '2c. 当前需求若包含指代（如“这个”“它”“上面的”“继续”“换个版本”）或延续上一轮任务，'
          '必须结合下方提供的对话上下文还原真实对象、文件、项目名与版本，'
          '并在任务 description 中写清具体名称，禁止只写“某个东西”这类模糊指代。\n'
          '3. role 只能是 code / review / search / terminal / build / test，'
          '按任务性质选择：修改代码用 code，校验/审查用 review，检索用 search，'
          '运行命令用 terminal，构建用 build，跑测试用 test。\n'
          '4. 若下方存在专长子 Agent 与任务高度匹配，可在任务中填写 '
          '"agent_id" 指定它；不确定就省略，由宿主按 role 自动分配。\n'
          '5. 只输出合法 JSON 对象：'
          '{"tasks":[{"title":"简短标题","description":"自包含任务描述",'
          '"role":"code","agent_id":"可选","depends_on":[依赖任务索引]}]}。'
          '不要输出解释文字或 Markdown 代码块标记。\n'
          '可用子 Agent：\n${agentsInfo.toString()}';
      final String hist = historyContext.trim();
      final String basePrompt = hist.isEmpty
          ? '请把以下需求拆成 JSON 计划：\n\n$requirement'
          : '以下是当前会话最近的对话上下文（用于理解指代与延续需求）：\n$hist\n\n'
              '请结合上下文，把以下当前需求还原为具体任务并拆成 JSON 计划：\n\n$requirement';
      if (promptHooks != null) {
        try {
          planSystem = await promptHooks!
              .apply('plan', planSystem, context: <String, dynamic>{'agent_id': id, 'kind': 'plan_system'});
          // hook 在请求时对用户提示词统一处理，重试反馈在 hook 之后附加。
        } catch (_) {}
      }
      Future<PlanValidationResult?> requestPlan(String prompt) async {
        try {
          String planPrompt = prompt;
          if (promptHooks != null) {
            try {
              planPrompt = await promptHooks!.apply('plan', planPrompt,
                  context: <String, dynamic>{'agent_id': id, 'kind': 'plan_user'});
            } catch (_) {}
          }
          final String raw =
              await models.complete(cid, planPrompt, systemPrompt: planSystem);
          return validatePlanText(
            raw,
            fallbackRequirement: requirement,
            validateAgents: true,
          );
        } catch (e) {
          logger.warn(id,
              'makePlan 模型调用失败，使用需求原文: ${Logger.redact(e.toString())}');
          return null;
        }
      }

      final PlanValidationResult? first = await requestPlan(basePrompt);
      if (first != null) {
        result = first;
        if (!first.ok) {
          logger.warn(id,
              '计划校验发现问题，反馈模型重试一次: ${first.issues.take(6).join('; ')}');
          final String feedback = '上一次计划存在以下问题：\n- ${first.issues.take(10).join('\n- ')}\n'
              '请重新输出完整、合法的 JSON 计划（只输出 JSON，不要解释）。';
          final PlanValidationResult? second =
              await requestPlan('$basePrompt\n\n$feedback');
          if (second != null) {
            result = second;
            if (!second.ok) {
              logger.warn(id,
                  '计划重试后仍有问题，按已规范化计划执行: ${second.issues.take(6).join('; ')}');
            }
          }
        }
      }
    }
    final Plan plan = result.plan;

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
        assignedAgentId: item.agentId,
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

  /// 选择子 Agent：任务显式指定 agent_id > 用户角色覆盖 > 同角色匹配 > 任意可用。
  SubAgent? _pick(String role, {String? preferredAgentId}) {
    if (preferredAgentId != null &&
        preferredAgentId.isNotEmpty &&
        _subAgents.containsKey(preferredAgentId)) {
      return _subAgents[preferredAgentId];
    }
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
      final SubAgent? agent = _pick(task.role, preferredAgentId: task.assignedAgentId);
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