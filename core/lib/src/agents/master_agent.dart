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
import 'self_config_tools.dart';
import 'sub_agent.dart';
import 'supervisor.dart';
import 'prompt_hooks.dart';
import '../bus/message_bus.dart';
import '../models/context_catalog.dart';
import '../models/model_client.dart';
import '../models/model_config.dart';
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

  /// 主控模型自己判断：这次该不该开值守（盯着子 Agent 干完再验收）。
  /// null = 模型没表态，交给宿主决定。
  final bool? supervise;
  Plan(this.tasks, {this.supervise});

  Map<String, dynamic> toJson() => <String, dynamic>{
        'tasks': tasks.map((PlanItem t) => t.toJson()).toList(),
        if (supervise != null) 'supervise': supervise,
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

  /// 宿主提供的项目上下文生成器（项目规约 + 仓库地图）。
  ///
  /// 主控用它优化任务拆分，子 Agent 用它定位文件；不注入也能跑（降级为旧行为）。
  String Function(String taskText)? contextProvider;

  /// 本次运行累计的 token 用量（按子 Agent 执行结束时的统计汇总）。
  TokenUsage usageTotals = TokenUsage.zero;

  /// 「经理」值守配置：并发数、巡检上限、自加活上限、派生层级等。
  ///
  /// 默认并发 5、各种上限 3；两端设置面板都会写这里。
  SupervisorConfig supervisor = SupervisorConfig();

  /// 本次需求原文（值守判定要看用户有没有说“直到完成/不用巡检”）。
  String _currentRequirement = '';

  /// 由宿主在拆计划前告知本次需求原文（网页端直接 makePlan/enqueuePlan 时用）。
  set currentRequirement(String text) => _currentRequirement = text;

  /// 计划里主控模型自己给的值守意愿（null = 没表态）。
  bool? _planSupervise;

  /// 子任务状态事件（完成/失败/取消），值守循环靠它被唤醒。
  final List<Map<String, dynamic>> _events = <Map<String, dynamic>>[];
  Completer<void>? _wake;

  void _pushEvent(Map<String, dynamic> event) {
    _events.add(event);
    final Completer<void>? w = _wake;
    if (w != null && !w.isCompleted) w.complete();
    _wake = null;
  }

  List<Map<String, dynamic>> _takeEvents() {
    final List<Map<String, dynamic>> out =
        List<Map<String, dynamic>>.of(_events);
    _events.clear();
    return out;
  }

  /// 等一批事件；[timeout] 到了还没动静就返回空（用于"空闲巡检"）。
  Future<List<Map<String, dynamic>>> _drainEvents(Duration timeout) async {
    if (_events.isNotEmpty) return _takeEvents();
    final Completer<void> c = Completer<void>();
    _wake = c;
    try {
      await c.future.timeout(timeout);
    } on TimeoutException {
      if (identical(_wake, c)) _wake = null;
    }
    return _takeEvents();
  }

  Future<Map<String, AgentResult>>? _runFuture;

  /// 已完成任务的事实交接（按完成顺序，给后续子 Agent 直接引用）。
  final List<String> _handoffs = <String>[];

  /// 本轮会话历史（由 execute 传入）。单任务计划时直接交给子 Agent，
  /// 不再让它隔着一层计划去猜用户到底说了什么。
  List<ChatMessage> _sessionHistory = const <ChatMessage>[];
  bool _singleTaskRun = false;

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
    if (contextProvider != null) agent.contextProvider ??= contextProvider;
    if (agent.depth <= 0) agent.depth = 1;
    attachDelegate(agent);
    _subAgents[agent.id] = agent;
  }

  /// 给某个 Agent 装上「往下派活」的能力（子→孙→曾孙，受 maxDepth 限制）。
  void attachDelegate(SubAgent agent) {
    agent.maxDepth = supervisor.maxDepth;
    agent.delegateTo = (List<Map<String, dynamic>> tasks) =>
        _dispatchFromChild(agent, tasks);
  }

  /// 会话内已派生出的下层 Agent 数量（用于 maxSpawnAgents 限额）。
  int _spawnedAgents = 0;

  /// 子 Agent 要求派活：为每个子任务开一个下层 Agent，并行执行并回收结果。
  Future<List<Map<String, dynamic>>> _dispatchFromChild(
    SubAgent parent,
    List<Map<String, dynamic>> tasks,
  ) async {
    final int childDepth = parent.depth + 1;
    if (childDepth > supervisor.maxDepth) {
      throw StateError(
          '已经到最底层（${parent.depth}/${supervisor.maxDepth}），不能再往下派生。');
    }
    final List<Future<Map<String, dynamic>>> runs =
        <Future<Map<String, dynamic>>>[];
    for (int i = 0; i < tasks.length; i++) {
      final Map<String, dynamic> spec = tasks[i];
      if (_spawnedAgents >= supervisor.maxSpawnAgents) {
        throw StateError(
            '运行中新开 Agent 已达上限 ${supervisor.maxSpawnAgents} 个，请自己完成剩余工作。');
      }
      final String role = allowedRoles.contains((spec['role'] ?? '').toString())
          ? (spec['role'] ?? '').toString()
          : 'code';
      final SubAgent? base =
          _pick(role, preferredAgentId: (spec['agent_id'] ?? '').toString());
      if (base == null) {
        throw StateError('没有可用的 $role 子 Agent');
      }
      _spawnedAgents += 1;
      final SubAgent child = base.forkForParallel()
        ..depth = childDepth
        ..maxDepth = supervisor.maxDepth;
      attachDelegate(child);
      final String title = (spec['title'] ?? '子任务 ${i + 1}').toString();
      final String desc = (spec['description'] ?? '').toString();
      logger.info(id, '派生 depth=$childDepth 的 ${child.role} Agent 执行：$title');
      runs.add(child
          .execute(AgentTask(
            id: 'd${childDepth}-${_spawnedAgents}',
            parentId: parent.id,
            title: title,
            description: desc,
            role: role,
            context: <String, dynamic>{'handoff': _handoffDigest()},
          ))
          .then((AgentResult r) => <String, dynamic>{
                'title': title,
                'ok': r.ok,
                'output': r.output['text'] ?? r.output['summary'] ?? '',
                'error': r.error ?? '',
              })
          .catchError((Object e) => <String, dynamic>{
                'title': title,
                'ok': false,
                'error': e.toString(),
              }));
    }
    return Future.wait(runs);
  }

  /// 注入项目上下文生成器；对已注册与未来的子 Agent 均生效。
  void attachContextProvider(String Function(String taskText) provider) {
    contextProvider = provider;
    for (final SubAgent a in _subAgents.values) {
      a.contextProvider ??= provider;
    }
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
      _currentRequirement = task.description;
      _sessionHistory =
          (task.context['history_messages'] as List?)
              ?.whereType<ChatMessage>()
              .toList(growable: false) ??
          const <ChatMessage>[];
      final Plan plan = (looksTrivial(task.description) ||
              toolRegistry?.toolMode == 'minimal')
          ? enqueuePlan(Plan(<PlanItem>[
              PlanItem(
                title: '直接执行',
                description: task.description,
                role: 'code',
              ),
            ]))
          : await makePlan(
              task.description,
              historyContext: (task.context['conversation'] ?? '').toString(),
              history: _sessionHistory,
            );
      // 一步就能做完的需求不必再套一层"拆解"：让执行者直接拿到原始对话。
      _singleTaskRun = plan.tasks.length == 1;
      final Map<String, AgentResult> results = await runQueue();
      final bool allOk = results.values.every((AgentResult r) => r.ok);
      return AgentResult(
        ok: allOk,
        state: allOk ? TaskState.done : TaskState.failed,
        output: <String, dynamic>{
          'results': results.map((String k, AgentResult v) =>
              MapEntry<String, dynamic>(k, v.output)),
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

  /// 从被截断的计划 JSON 里抢救出「已经写完整」的任务对象。
  ///
  /// 纯字符串扫描 + 花括号配平：跳过字符串内的括号与转义，逐个对象尝试解析，
  /// 解析成功的才收，残缺的那个直接丢弃。
  static List<PlanItem> salvageTruncatedPlan(String raw) {
    final int arrStart = raw.indexOf('[');
    if (arrStart < 0) return <PlanItem>[];
    final List<Map<String, dynamic>> objects = <Map<String, dynamic>>[];
    int depth = 0;
    int objStart = -1;
    bool inString = false;
    bool escaped = false;
    for (int i = arrStart + 1; i < raw.length; i++) {
      final String ch = raw[i];
      if (inString) {
        if (escaped) {
          escaped = false;
        } else if (ch == r'\') {
          escaped = true;
        } else if (ch == '"') {
          inString = false;
        }
        continue;
      }
      if (ch == '"') {
        inString = true;
        continue;
      }
      if (ch == '{') {
        if (depth == 0) objStart = i;
        depth++;
      } else if (ch == '}') {
        depth--;
        if (depth == 0 && objStart >= 0) {
          try {
            final Object? decoded = jsonDecode(raw.substring(objStart, i + 1));
            if (decoded is Map) {
              objects.add(Map<String, dynamic>.from(decoded));
            }
          } catch (_) {
            // 这个对象本身有问题，跳过。
          }
          objStart = -1;
        }
      }
    }
    final List<PlanItem> out = <PlanItem>[];
    for (final Map<String, dynamic> e in objects) {
      final String title = (e['title'] ?? '').toString().trim();
      final String desc = (e['description'] ?? '').toString().trim();
      if (title.isEmpty || desc.isEmpty) continue;
      final List<int> deps = <int>[];
      final Object? rawDeps = e['depends_on'];
      if (rawDeps is List) {
        for (final Object? d in rawDeps) {
          if (d is num) deps.add(d.toInt());
        }
      }
      final String? agentId = e['agent_id']?.toString().trim();
      out.add(PlanItem(
        title: title,
        description: desc,
        role: (e['role'] ?? 'code').toString().trim(),
        agentId: (agentId == null || agentId.isEmpty) ? null : agentId,
        dependsOn: deps,
      ));
      if (out.length >= maxPlanTasks) break;
    }
    return out;
  }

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
    bool? wantSupervise;
    List<PlanItem> parsed = <PlanItem>[];
    final String fallbackDesc = (fallbackRequirement ?? raw).trim().isEmpty
        ? '实现需求'
        : (fallbackRequirement ?? raw).trim();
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
          final Object? sup = decoded['supervise'];
          if (sup is bool) wantSupervise = sup;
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
                agentId: (agentId == null || agentId.isEmpty) ? null : agentId,
                dependsOn: deps,
              ));
            }
          }
        }
      }
    } catch (_) {
      issues.add('计划 JSON 解析失败');
    }

    // 输出被长度上限截断时，JSON 会断在半截。此时不要整份丢掉退化成单个任务，
    // 先把已经完整的任务对象抢救出来（这是"同一需求在这里变笨"的常见成因）。
    if (parsed.isEmpty) {
      final List<PlanItem> salvaged = salvageTruncatedPlan(raw);
      if (salvaged.isNotEmpty) {
        parsed = salvaged;
        issues.removeWhere((String i) =>
            i == '计划 JSON 解析失败' || i == '回复不是合法 JSON 计划');
        issues.add('计划 JSON 不完整（疑似触及输出上限），已保留 ${salvaged.length} 个完整任务');
      }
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
        ], supervise: wantSupervise),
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
    return PlanValidationResult(Plan(normalized, supervise: wantSupervise), issues);
  }

  /// 生成计划：优先调用主控模型；计划不合法时带问题反馈重试一次；
  /// 仍失败则退化为单个 code 任务。
  static int _masterMsgTokens(ChatMessage m) =>
      6 + SubAgent.estimateTokens(m.content);

  /// 整理传入的会话历史：优先结构化消息，其次兼容旧的纯文本上下文。
  List<ChatMessage> _normalizeHistory(
      List<ChatMessage> history, String rawContext) {
    if (history.isNotEmpty) {
      return history
          .where((ChatMessage m) =>
              (m.role == 'user' || m.role == 'assistant') &&
              m.content.trim().isNotEmpty)
          .toList(growable: false);
    }
    final String raw = rawContext.trim();
    if (raw.isEmpty) return const <ChatMessage>[];
    final List<ChatMessage> out = <ChatMessage>[];
    for (final String line in raw.split('\n')) {
      final String t = line.trim();
      if (t.isEmpty) continue;
      if (t.startsWith('用户：') || t.startsWith('用户:')) {
        out.add(ChatMessage('user', t.substring(3).trim()));
      } else if (t.startsWith('ForgeAI：') || t.startsWith('ForgeAI:')) {
        out.add(ChatMessage('assistant', t.substring(8).trim()));
      } else if (out.isNotEmpty) {
        out[out.length - 1] =
            ChatMessage(out.last.role, '${out.last.content}\n$t');
      } else {
        out.add(ChatMessage('user', t));
      }
    }
    return out;
  }

  List<List<ChatMessage>> _splitConvTurns(List<ChatMessage> messages) {
    final List<List<ChatMessage>> turns = <List<ChatMessage>>[];
    List<ChatMessage> current = <ChatMessage>[];
    for (final ChatMessage m in messages) {
      if (m.role == 'user' && current.isNotEmpty) {
        turns.add(current);
        current = <ChatMessage>[];
      }
      current.add(m);
    }
    if (current.isNotEmpty) turns.add(current);
    return turns;
  }

  String _localConvSummary(List<ChatMessage> messages) {
    final List<String> parts = <String>[];
    int budget = 2400;
    for (final ChatMessage m in messages.reversed) {
      if (budget <= 0) break;
      final String c = m.content.trim();
      if (c.isEmpty) continue;
      final String one = c.length > 420 ? '${c.substring(0, 420)}…' : c;
      final String piece = '${m.role == 'user' ? '用户' : 'ForgeAI'}：$one';
      parts.add(piece.length > budget ? piece.substring(0, budget) : piece);
      budget -= piece.length;
    }
    return parts.reversed.join('\n');
  }

  Future<String> _summarizeConv(
      List<ChatMessage> dropped, ModelConfig? cfg, String? cid) async {
    final String fallback = _localConvSummary(dropped);
    if (cid == null || !models.has(cid)) return fallback;
    final StringBuffer sb = StringBuffer();
    for (final ChatMessage m in dropped) {
      final String c = m.content.trim();
      if (c.isEmpty) continue;
      final String p = c.length > 1200 ? '${c.substring(0, 1200)}…' : c;
      sb.writeln('${m.role == 'user' ? '用户' : 'ForgeAI'}：$p');
    }
    String transcript = sb.toString();
    if (transcript.length > 14000) {
      transcript = transcript.substring(transcript.length - 14000);
    }
    if (transcript.trim().isEmpty) return fallback;
    const String sys = '你是对话压缩器。请把以下较早的会话记录压缩成简洁、忠实的事实摘要，'
        '保留：用户的所有目标与要求、提到的项目/文件/版本/链接、已完成的结论、未完成事项与下一步。'
        '不要编造记录里没有的内容，只输出摘要正文。';
    try {
      final String raw =
          await models.complete(cid, transcript, systemPrompt: sys);
      final String t = raw.trim();
      if (t.isNotEmpty) return t.length > 2600 ? t.substring(0, 2600) : t;
    } catch (_) {}
    return fallback;
  }

  /// 按主控模型的压缩阈值整理完整会话：
  /// 未超过阈值（上下文窗口 × 70%~80%）时原样保留全部消息；
  /// 超过时把较早轮次压缩成摘要，只保留最近轮次，并确保不超过模型窗口。
  Future<Map<String, dynamic>> _preparePlanConversation({
    required List<ChatMessage> history,
    required String requirement,
    required ModelConfig? cfg,
    required String? cid,
    required String systemPrompt,
  }) async {
    final int window =
        cfg?.effectiveContextWindow ?? ModelContextCatalog.defaultContextWindow;
    final double ratio = cfg?.contextCompressRatio ?? 0.75;
    final int trigger = (window * ratio).round();
    final int reqTokens = SubAgent.estimateTokens(requirement);
    int historyTokens = 0;
    for (final ChatMessage m in history) {
      historyTokens += _masterMsgTokens(m);
    }
    List<ChatMessage> kept = List<ChatMessage>.of(history);
    String summary = '';
    bool compressed = false;
    if (history.isNotEmpty && historyTokens + reqTokens > trigger) {
      final List<List<ChatMessage>> turns = _splitConvTurns(kept);
      if (turns.length > 1) {
        final int target = ((trigger * 0.65).round()).clamp(512, window);
        int remaining = historyTokens;
        int drop = 0;
        final List<ChatMessage> dropped = <ChatMessage>[];
        while (turns.length - drop > 1 && remaining + reqTokens > target) {
          dropped.addAll(turns[drop]);
          for (final ChatMessage m in turns[drop]) {
            remaining -= _masterMsgTokens(m);
          }
          drop++;
        }
        if (dropped.isNotEmpty) {
          summary = await _summarizeConv(dropped, cfg, cid);
          compressed = true;
          kept = <ChatMessage>[];
          for (int i = drop; i < turns.length; i++) {
            kept.addAll(turns[i]);
          }
        }
      }
    }
    // 安全预算：系统提示词 + 本轮需求 + 输出 token + 余量。
    final int reserve = (cfg?.maxTokens ?? 8192) +
        4000 +
        SubAgent.estimateTokens(systemPrompt) +
        600;
    int hardBudget = window - reserve;
    if (hardBudget < 1024) hardBudget = 1024;
    final int summaryTokens = SubAgent.estimateTokens(summary);
    final int keptBudget = hardBudget - reqTokens - summaryTokens - 160;
    if (kept.isNotEmpty && keptBudget > 0) {
      int keptTokens = 0;
      for (final ChatMessage m in kept) {
        keptTokens += _masterMsgTokens(m);
      }
      if (keptTokens > keptBudget) {
        kept = SubAgent.trimMessages(kept, maxTokens: keptBudget);
      }
    } else if (keptBudget <= 0) {
      kept = <ChatMessage>[];
    }
    return <String, dynamic>{
      'summary': summary,
      'messages': kept,
      'compressed': compressed,
      'window': window,
      'trigger': trigger,
      'tokens': historyTokens,
    };
  }

  Future<Plan> makePlan(String requirement,
      {String historyContext = '',
      List<ChatMessage> history = const <ChatMessage>[]}) async {
    _currentRequirement = requirement;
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
          '2d. 你是经理，手下是能同时干活的多个子 Agent：需求里有几件互不依赖的事'
          '（比如“改后端 + 改前端 + 补测试”“查三个来源”“两个模块各写一份”），'
          '就拆成几个任务用 depends_on 连成 DAG，让它们并行跑；'
          '真正串行才写依赖，不要为了整齐把能并行的都串起来。\n'
          '2c. 当前需求若包含指代（如“这个”“它”“上面的”“继续”“换个版本”）或延续上一轮任务，'
          '必须结合下方提供的对话上下文还原真实对象、文件、项目名与版本，'
          '并在任务 description 中写清具体名称，禁止只写“某个东西”这类模糊指代。\n'
          '3. role 只能是 code / review / search / terminal / build / test，'
          '按任务性质选择：修改代码用 code，校验/审查用 review，检索用 search，'
          '运行命令用 terminal，构建用 build，跑测试用 test。\n'
          '4. 若下方存在专长子 Agent 与任务高度匹配，可在任务中填写 '
          '"agent_id" 指定它；不确定就省略，由宿主按 role 自动分配。\n'
          '5. 只输出合法 JSON 对象：'
          '{"supervise":true或false,'
          '"tasks":[{"title":"简短标题","description":"自包含任务描述",'
          '"role":"code","agent_id":"可选","depends_on":[依赖任务索引]}]}。'
          '不要输出解释文字或 Markdown 代码块标记。\n'
          '6. supervise 由你自己判断要不要开值守（开了你就是全程在场的经理：'
          '子任务一有结果就看一眼，能给自己加活、打回重做、验收后才收工）。\n'
          '   开（true）：交付物要一次做到底、多步且要反复验收、用户明确说'
          '“直到完成/直到产出/盯着做完/别停”，或者这件事容易半途而废、需要有人兜底。\n'
          '   不开（false）：一句话能答完的问题、单文件小改、纯查询或解释、'
          '用户只想马上看到结果不想被过程打扰。\n'
          '   拿不准时：任务之间有依赖或总步数 ≥3 就给 true。\n'
          '可用子 Agent：\n${agentsInfo.toString()}';
      planSystem = '$planSystem\n\n'
          '拆任务时按真实能力规划：子 Agent 可以自己装命令、自己写技能、自己接 MCP，'
          '所以环境缺工具不是拆掉这一步的理由，写进任务让它自扩即可。\n'
          '$selfConfigGuide';
      // 项目规约 + 仓库结构：拆任务时就知道有哪些模块、文件该落在哪。
      if (contextProvider != null) {
        try {
          final String ctx = contextProvider!(requirement).trim();
          if (ctx.isNotEmpty) {
            planSystem = '$planSystem\n\n'
                '项目现状（拆解任务时据此写明具体文件与目录，不要凭空编造路径）：\n'
                '${ctx.length > 2600 ? '${ctx.substring(0, 2600)}\n…（已截断）' : ctx}';
          }
        } catch (e) {
          logger.warn(id, '计划上下文生成失败: ${Logger.redact(e.toString())}');
        }
      }
      final List<ChatMessage> conv = _normalizeHistory(history, historyContext);
      final ModelConfig? cfg = models.get(cid);
      final Map<String, dynamic> prepared = await _preparePlanConversation(
        history: conv,
        requirement: requirement,
        cfg: cfg,
        cid: cid,
        systemPrompt: planSystem,
      );
      final String summary = (prepared['summary'] ?? '').toString().trim();
      final List<ChatMessage> kept =
          (prepared['messages'] as List).cast<ChatMessage>();
      final bool compressed = prepared['compressed'] == true;
      final StringBuffer ctxBuf = StringBuffer();
      if (summary.isNotEmpty) {
        ctxBuf
          ..writeln('【更早对话摘要（原文过长已自动压缩）】')
          ..writeln(summary);
      }
      if (kept.isNotEmpty) {
        if (ctxBuf.isNotEmpty) ctxBuf.writeln();
        ctxBuf.writeln(compressed ? '【最近对话（未压缩部分）】' : '【本会话完整对话记录】');
        for (final ChatMessage m in kept) {
          ctxBuf.writeln(
              '${m.role == 'user' ? '用户' : 'ForgeAI'}：${m.content.trim()}');
        }
      }
      if (conv.isNotEmpty) {
        logger.info(
          id,
          'planner conversation: ${conv.length} msgs, ~${prepared['tokens']} tokens, '
          'trigger=${prepared['trigger']}, compressed=$compressed',
        );
      }
      final String contextBlock = ctxBuf.toString().trim();
      final String basePrompt = contextBlock.isEmpty
          ? '请把以下需求拆成 JSON 计划：\n\n$requirement'
          : '$contextBlock\n\n'
              '请结合以上完整会话上下文，理解指代与延续需求，'
              '把以下当前需求还原为具体任务并拆成 JSON 计划：\n\n$requirement';
      if (promptHooks != null) {
        try {
          planSystem = await promptHooks!.apply('plan', planSystem,
              context: <String, dynamic>{
                'agent_id': id,
                'kind': 'plan_system'
              });
          // hook 在请求时对用户提示词统一处理，重试反馈在 hook 之后附加。
        } catch (_) {}
      }
      Future<PlanValidationResult?> requestPlan(String prompt) async {
        try {
          String planPrompt = prompt;
          if (promptHooks != null) {
            try {
              planPrompt = await promptHooks!.apply('plan', planPrompt,
                  context: <String, dynamic>{
                    'agent_id': id,
                    'kind': 'plan_user'
                  });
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
          logger.warn(
              id, 'makePlan 模型调用失败，使用需求原文: ${Logger.redact(e.toString())}');
          return null;
        }
      }

      final PlanValidationResult? first = await requestPlan(basePrompt);
      if (first != null) {
        result = first;
        if (!first.ok) {
          logger.warn(
              id, '计划校验发现问题，反馈模型重试一次: ${first.issues.take(6).join('; ')}');
          final bool looksTruncated = first.issues.any(
              (String i) => i.contains('不完整') || i.contains('解析失败'));
          final String feedback =
              '上一次计划存在以下问题：\n- ${first.issues.take(10).join('\n- ')}\n'
              '请重新输出完整、合法的 JSON 计划（只输出 JSON，不要解释）。'
              '${looksTruncated ? '如果是因为内容太长被截断：把任务数量减少到 3 个以内，'
                  '每个 description 控制在 200 字内，先出可执行的最小计划。' : ''}';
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
    return enqueuePlan(result.plan);
  }

  /// 把计划落进队列并广播。抽出来是为了让"短需求免规划"走同一条入队路径。
  Plan enqueuePlan(Plan plan) {
    _planSupervise = plan.supervise;
    // 使用时间戳前缀保证多次提交的 id 唯一。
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

  /// 短需求（无明确工程动作）不值得先花一次模型调用去"拆解"。
  ///
  /// 拆解本身会丢掉细节：用户说"这个报错怎么办"，planner 容易把它写成
  /// "分析并修复项目问题"，执行者只能猜。短句直接执行反而更准。
  static bool looksTrivial(String text) {
    final String t = text.trim();
    if (t.isEmpty || t.length > 40) return false;
    const List<String> engineering = <String>[
      '实现',
      '开发',
      '重构',
      '搭建',
      '接入',
      '新增',
      '修复',
      '迁移',
      '部署',
      '测试',
      '优化',
      '改造',
      '升级',
      '创建',
      '生成',
      '写',
      '页面',
      '接口',
      '组件',
      '脚本',
      '项目',
      '整个',
      '全部',
      '所有',
      '逐个',
    ];
    for (final String w in engineering) {
      if (t.contains(w)) return false;
    }
    return true;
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

  /// 把已完成任务的真实产出压成给后续子 Agent 的交接文本。
  ///
  /// 目的：让后续任务从"既定事实"开始，而不是重新猜上一步做了什么。
  /// 只记录可核对的东西：改过的文件、跑过的命令与成败、结论摘要。
  static String describeHandoff(Task task, AgentResult result) {
    final StringBuffer sb = StringBuffer()
      ..writeln('[${task.title}｜${task.role}｜${result.ok ? '完成' : '失败'}]');
    final Object? toolOutput = result.output['tool_output'];
    final Object? used =
        toolOutput is Map ? toolOutput['tools_used'] : null;
    final List<String> files = <String>[];
    final List<String> commands = <String>[];
    if (used is List) {
      for (final Object? item in used) {
        if (item is! Map) continue;
        final String name = (item['name'] ?? '').toString();
        final Object? args = item['arguments'];
        final Map<dynamic, dynamic> a =
            args is Map ? args : <dynamic, dynamic>{};
        final bool ok = item['ok'] == true;
        if (name == 'fs.write' || name == 'fs.create' || name == 'fs.delete') {
          final String p = (a['path'] ?? '').toString();
          if (p.isNotEmpty) {
            files.add('$p${ok ? '' : '（失败）'}');
          }
        } else if (name == 'terminal.run') {
          final String cmd = (a['command'] ?? '').toString().replaceAll('\n', ' ');
          if (cmd.isNotEmpty) {
            final String shortCmd =
                cmd.length > 120 ? '${cmd.substring(0, 120)}…' : cmd;
            commands.add('$shortCmd → ${ok ? '成功' : '失败'}');
          }
        }
      }
    }
    if (files.isNotEmpty) {
      sb.writeln('- 涉及文件：${files.toSet().join('、')}');
    }
    if (commands.isNotEmpty) {
      sb.writeln('- 执行命令：${commands.take(6).join('；')}');
    }
    if (!result.ok && (result.error ?? '').isNotEmpty) {
      final String err = result.error!;
      sb.writeln(
          '- 失败原因：${err.length > 400 ? '${err.substring(0, 400)}…' : err}');
    }
    final Object? modelOutput = result.output['model_output'];
    if (modelOutput is String && modelOutput.trim().isNotEmpty) {
      final String t = modelOutput.trim();
      sb.writeln('- 结论：${t.length > 500 ? '${t.substring(0, 500)}…' : t}');
    }
    return sb.toString().trimRight();
  }

  /// 汇总给下一个子 Agent 的交接文本，控制在约 3000 字（保留最近的）。
  String _handoffDigest({int maxChars = 3000}) {
    if (_handoffs.isEmpty) return '';
    final StringBuffer sb = StringBuffer();
    for (int i = _handoffs.length - 1; i >= 0; i--) {
      final String piece = _handoffs[i];
      if (sb.length + piece.length + 2 > maxChars) break;
      sb
        ..writeln(piece)
        ..writeln();
    }
    return sb.toString().trimRight();
  }

  /// 用户原话里明确要求「盯到底」的说法。
  static const List<String> _superviseOnHints = <String>[
    '巡检',
    '盯',
    '守着',
    '直到完成',
    '直到做完',
    '直到交付',
    '直到产出',
    '做完为止',
    '完成为止',
    '完成之前',
    '持续跟进',
    '一直跟进',
    '别停',
    '不要停',
    '全部做完',
    '验收为止',
  ];

  /// 用户原话里明确说「别盯」的说法。
  static const List<String> _superviseOffHints = <String>[
    '不用巡检',
    '不要巡检',
    '别巡检',
    '不用盯着',
    '不要盯着',
    '别盯着',
    '不用管过程',
    '别管过程',
    '一次性做完就行',
    '直接给结果就行',
  ];

  /// 决定这次要不要值守。优先级：用户原话 > 设置里的模式 > 主控模型自己的判断。
  ({bool on, String why}) _resolveSupervise(SupervisorConfig cfg) {
    if (!cfg.allows) {
      return (
        on: false,
        why: cfg.enabled ? '设置里选了不值守（off），直接跑完交付' : '值守已停用',
      );
    }
    final String req = _currentRequirement;
    for (final String hint in _superviseOffHints) {
      if (req.contains(hint)) {
        return (on: false, why: '你说了“$hint”，这次不值守，直接跑完交付');
      }
    }
    for (final String hint in _superviseOnHints) {
      if (req.contains(hint)) {
        return (on: true, why: '你说了“$hint”，这次全程值守，做到你自己验收通过');
      }
    }
    if (cfg.mode == 'on') {
      return (on: true, why: '设置里选了每次都值守');
    }
    if (_planSupervise == true) {
      return (on: true, why: '主控模型判断这次要盯着做完');
    }
    if (_planSupervise == false) {
      return (on: false, why: '主控模型判断这次不用值守，直接交付');
    }
    if (queue.tasks.length > 1) {
      return (on: true, why: '计划有多步，按默认盯着');
    }
    return (on: false, why: '单任务，不值守直接干完');
  }

  Future<Map<String, AgentResult>> _runQueueInner() async {
    _handoffs.clear();
    _takeEvents();
    _spawnedAgents = 0;
    final Map<String, AgentResult> results = <String, AgentResult>{};
    final Map<String, Future<void>> running = <String, Future<void>>{};
    final SupervisorConfig cfg = supervisor;
    final int slots = cfg.concurrency < 1 ? 1 : cfg.concurrency;
    int selfAssigned = 0;
    int reviews = 0;
    int redos = 0;
    int seq = 0;
    Duration idle = Duration(seconds: cfg.idleReviewSeconds);
    bool stop = false;
    int parallelBatches = 0;
    // 值守开不开不由代码写死：用户原话 > 设置里的模式 > 主控模型自己的判断。
    final ({bool on, String why}) mode = _resolveSupervise(cfg);
    final bool supervise = mode.on;
    logger.info(id, '值守${supervise ? '开启' : '关闭'}：${mode.why}');
    emitStatus('plan', TaskState.pending, payload: <String, dynamic>{
      'activity': <String, dynamic>{
        'kind': 'supervisor',
        'action': supervise ? 'supervise-on' : 'supervise-off',
        'reason': mode.why,
        'trigger': 'mode',
      }
    });

    /// 同一个子 Agent 实例正在跑几个任务（>1 时新任务用隔离副本）。
    final Map<String, int> agentBusy = <String, int>{};

    /// 子任务收尾时把结果推给值守循环。
    Future<void> launch(Task t) {
      final SubAgent? picked =
          _pick(t.role, preferredAgentId: t.assignedAgentId);
      final bool busy = picked != null && (agentBusy[picked.id] ?? 0) > 0;
      // 同角色已经有一个在跑就开副本，避免两个任务往一个实例里写状态。
      final SubAgent? agent = busy ? picked.forkForParallel() : picked;
      if (picked != null && !busy) {
        agentBusy[picked.id] = (agentBusy[picked.id] ?? 0) + 1;
      }
      running[t.id] = _runOneTask(t, agent, results).whenComplete(() {
        running.remove(t.id);
        if (picked != null && !busy) {
          final int left = (agentBusy[picked.id] ?? 1) - 1;
          if (left <= 0) {
            agentBusy.remove(picked.id);
          } else {
            agentBusy[picked.id] = left;
          }
        }
        final AgentResult? r = results[t.id];
        _pushEvent(<String, dynamic>{
          'task_id': t.id,
          'title': t.title,
          'role': t.role,
          'ok': r?.ok == true,
          'state': t.state,
          if (r != null && !r.ok) 'error': r.error ?? '',
        });
      });
      return running[t.id]!;
    }

    Future<void> applyDecision(SupervisorDecision d, String trigger) async {
      logger.info(id, '值守决策[$trigger]: ${d.action} — ${d.reason}');
      emitStatus('plan', TaskState.running, payload: <String, dynamic>{
        'activity': <String, dynamic>{
          'kind': 'supervisor',
          'action': d.action,
          'reason': d.reason,
          'trigger': trigger,
        }
      });
      if (d.nextReviewSeconds > 0) {
        idle = Duration(seconds: d.nextReviewSeconds.clamp(5, 3600));
      }
      switch (d.action) {
        case 'finish':
          stop = true;
          break;
        case 'assign':
          for (final Map<String, dynamic> spec in d.tasks) {
            if (selfAssigned >= cfg.maxSelfAssign) break;
            final String title =
                (spec['title'] ?? '').toString().trim().isEmpty
                    ? '补充任务 ${seq + 1}'
                    : (spec['title'] ?? '').toString().trim();
            final String desc = (spec['description'] ?? '').toString().trim();
            if (desc.isEmpty) continue;
            final String role = allowedRoles.contains(
                    (spec['role'] ?? '').toString().trim())
                ? (spec['role'] ?? '').toString().trim()
                : 'code';
            seq += 1;
            queue.add(Task(
              id: 'extra-$seq',
              title: title,
              description: desc,
              role: role,
              dependsOn: results.keys.toList(growable: false),
            ));
            selfAssigned += 1;
            logger.info(id, '经理自己加活：$title（role=$role）');
          }
          break;
        case 'redo':
          if (redos >= cfg.maxRedo) break;
          final String want = d.redoTitle.trim();
          Task? target;
          for (final Task t in queue.tasks) {
            if (t.state == TaskState.done &&
                (want.isEmpty || t.title == want || t.id == want)) {
              target = t;
              break;
            }
          }
          if (target != null) {
            redos += 1;
            seq += 1;
            queue.add(Task(
              id: 'redo-$seq',
              title: '${target.title}（重做）',
              description: target.description,
              role: target.role,
              dependsOn: const <String>[],
            ));
            logger.info(id, '打回重做：${target.title}');
          }
          break;
        default:
          break;
      }
    }

    while (!stop) {
      if (queue.allDone && running.isEmpty) break;
      // 1) 有空位就先派活
      final int free = slots - running.length;
      if (free > 0) {
        final List<Task> batch = queue.readyBatch(limit: free);
        if (batch.isNotEmpty) {
          if (batch.length > 1) parallelBatches += 1;
          for (final Task t in batch) {
            launch(t);
          }
          continue;
        }
      }
      if (running.isEmpty) break;
      if (!supervise) {
        // 不需要值守：等当前批次跑完即可。
        await Future.wait(running.values.toList(growable: false));
        continue;
      }
      // 2) 没活可派就值守：等事件，等不到就按自己的节奏巡检
      final List<Map<String, dynamic>> events = await _drainEvents(idle);
      if (stop) break;
      if (events.isNotEmpty) {
        // 同一批几乎同时结束，给 350ms 把事件收拢，避免一次完成唤醒一次。
        await Future<void>.delayed(const Duration(milliseconds: 350));
        events.addAll(_takeEvents());
      }
      if (events.isEmpty) {
        if (!supervise || reviews >= cfg.maxReviews) {
          // 额度用完就放慢节奏，别空烧 token。
          idle = Duration(
              seconds: (idle.inSeconds * 2).clamp(cfg.idleReviewSeconds, 900));
          continue;
        }
        reviews += 1;
        final SupervisorDecision d = await _supervise(
          trigger: '空闲巡检（${idle.inSeconds}s 无事件，第 $reviews/${cfg.maxReviews} 次）',
          running: running.keys.toList(growable: false),
          results: results,
          budget: _budgetText(cfg, selfAssigned, reviews, redos),
        );
        await applyDecision(d, 'idle');
      } else {
        final String brief = events
            .map((Map<String, dynamic> e) =>
                '${e['title']}（${e['role']}）→ ${e['ok'] == true ? '完成' : '失败'}'
                '${(e['error'] ?? '').toString().isEmpty ? '' : '：${e['error']}'}')
            .join('；');
        final bool anyFail =
            events.any((Map<String, dynamic> e) => e['ok'] != true);
        // 失败必须看一眼；计划全跑完了要验收一次；其余情况省 token 直接继续。
        final bool allSettled = queue.allDone;
        final bool worthReview = anyFail || allSettled || events.length >= 2;
        if (!worthReview) continue;
        if (reviews >= cfg.maxReviews) continue;
        reviews += 1;
        final SupervisorDecision d = await _supervise(
          trigger: '事件唤醒：$brief',
          running: running.keys.toList(growable: false),
          results: results,
          budget: _budgetText(cfg, selfAssigned, reviews, redos),
        );
        await applyDecision(d, anyFail ? 'failure' : 'events');
      }
    }
    // 收工前把还没跑的任务取消，避免队列里留悬挂状态。
    for (final Task t in queue.tasks) {
      if (!t.isTerminal && !running.containsKey(t.id)) t.cancel();
    }
    logger.info(id,
        '队列执行完毕，共 ${results.length} 个任务，并行批次 $parallelBatches 次');
    return results;
  }

  String _budgetText(
          SupervisorConfig cfg, int assigned, int reviews, int redos) =>
      '还能自己加活 ${cfg.maxSelfAssign - assigned} 次、'
      '还能巡检 ${cfg.maxReviews - reviews} 次、'
      '还能打回重做 ${cfg.maxRedo - redos} 次';

  /// 一次「经理巡检」：把当前局面交给模型，让它决定继续等、打回、补活还是收工。
  Future<SupervisorDecision> _supervise({
    required String trigger,
    required List<String> running,
    required Map<String, AgentResult> results,
    required String budget,
  }) async {
    final String? cid = modelConfigId;
    if (cid == null || !models.has(cid)) {
      return const SupervisorDecision(action: 'continue', reason: '无可用模型，跳过巡检');
    }
    final StringBuffer sb = StringBuffer();
    sb.writeln('【计划任务】');
    for (final Task t in queue.tasks) {
      final AgentResult? r = results[t.id];
      String state = t.state;
      if (t.state == TaskState.done) state = r?.ok == true ? '完成' : '完成但有错误';
      sb.writeln('- ${t.id} · ${t.title}（${t.role}）→ $state'
          '${r == null ? '' : '｜产出：${_brief(r.output)}'}');
    }
    if (running.isNotEmpty) {
      sb.writeln('\n【正在跑】${running.join('、')}');
    }
    sb.writeln('\n【触发】$trigger');
    sb.writeln('【额度】$budget');
    const String sys = '你是 ForgeAI 的主控经理。手下有多个子 Agent 在并行干活，'
        '现在你要巡检一次并决定下一步。\n'
        '可选动作：\n'
        '- continue：都在正常推进，什么都不用改（省 token，最常用）；\n'
        '- assign：发现漏了必要步骤或需要补一个任务，把它写进 tasks；\n'
        '- redo：某个已完成任务的产出明显不达标，要求重做（写 redo_title）；\n'
        '- finish：所有任务都完成且达到验收标准，可以收工。\n'
        '判断原则：不要为了显得负责而反复检查；产出看得过去就 continue 或 finish。\n'
        'next_review_seconds 可给出你希望的下次巡检间隔（秒，5~3600），不想改就不填。\n'
        '只输出 JSON：{"action":"continue","reason":"一句话",'
        '"next_review_seconds":30,"tasks":[{"title":"","description":"","role":"code"}],'
        '"redo_title":""}';
    try {
      final String raw = await models.complete(cid, sb.toString(), systemPrompt: sys);
      return _parseDecision(raw);
    } catch (e) {
      logger.warn(id, '巡检失败（按继续处理）: ${Logger.redact(e.toString())}');
      return const SupervisorDecision(action: 'continue', reason: '巡检调用失败');
    }
  }

  static String _brief(Object? output) {
    String text;
    if (output is Map) {
      text = (output['text'] ?? output['summary'] ?? output['output'] ??
              output.toString())
          .toString();
    } else {
      text = '${output ?? ''}';
    }
    text = text.replaceAll(RegExp(r'\s+'), ' ').trim();
    return text.length > 220 ? '${text.substring(0, 220)}…' : text;
  }

  /// 解析巡检结果；模型偶尔会带代码块或多余文字，这里做容错。
  static SupervisorDecision _parseDecision(String raw) {
    String text = raw.trim();
    final int a = text.indexOf('{');
    final int b = text.lastIndexOf('}');
    if (a < 0 || b <= a) {
      return const SupervisorDecision(action: 'continue', reason: '未给出 JSON');
    }
    text = text.substring(a, b + 1);
    Object? decoded;
    try {
      decoded = jsonDecode(text);
    } catch (_) {
      return const SupervisorDecision(action: 'continue', reason: '巡检 JSON 解析失败');
    }
    if (decoded is! Map) {
      return const SupervisorDecision(action: 'continue', reason: '巡检结果不是对象');
    }
    final String action = (decoded['action'] ?? 'continue').toString().trim();
    final List<Map<String, dynamic>> tasks = <Map<String, dynamic>>[];
    final Object? rawTasks = decoded['tasks'];
    if (rawTasks is List) {
      for (final Object? e in rawTasks) {
        if (e is Map) tasks.add(Map<String, dynamic>.from(e));
      }
    }
    final int next = (decoded['next_review_seconds'] is num)
        ? (decoded['next_review_seconds'] as num).toInt()
        : 0;
    return SupervisorDecision(
      action: <String>{'continue', 'assign', 'redo', 'finish'}.contains(action)
          ? action
          : 'continue',
      reason: (decoded['reason'] ?? '').toString(),
      nextReviewSeconds: next,
      tasks: tasks,
      redoTitle: (decoded['redo_title'] ?? '').toString(),
    );
  }

  /// 跑单个任务：装配依赖、发布派发事件、执行、收敛结果。
  Future<void> _runOneTask(
    Task task,
    SubAgent? agent,
    Map<String, AgentResult> results,
  ) async {
    if (agent != null && toolRegistry != null) {
      agent.toolRegistry ??= toolRegistry;
    }
    if (agent != null && contextProvider != null) {
      agent.contextProvider ??= contextProvider;
    }
    if (agent == null) {
      task.cancel();
      results[task.id] = AgentResult.failure('no sub agent for ${task.role}');
      return;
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
    final List<ChatMessage> agentHistoryBackup = agent.contextHistory;
    if (_singleTaskRun && _sessionHistory.isNotEmpty) {
      agent.contextHistory = List<ChatMessage>.of(_sessionHistory);
    }
    AgentResult result;
    try {
      result = await agent.execute(
        AgentTask(
          context: <String, dynamic>{
            'handoff': _handoffDigest(),
            if (_singleTaskRun && _sessionHistory.isNotEmpty)
              'direct_user_intent': true,
          },
          id: task.id,
          parentId: 'plan',
          title: task.title,
          description: task.description,
          role: task.role,
        ),
        control: task.control,
      );
      agent.contextHistory = agentHistoryBackup;
    } on OperationCancelledException {
      agent.contextHistory = agentHistoryBackup;
      if (!task.isTerminal) task.cancel();
      usageTotals = usageTotals + agent.usage;
      results[task.id] = AgentResult.cancelled();
      return;
    } catch (e) {
      agent.contextHistory = agentHistoryBackup;
      task.fail(e.toString());
      results[task.id] = AgentResult.failure(e.toString());
      return;
    }
    if (task.state == TaskState.cancelled ||
        result.state == TaskState.cancelled) {
      if (!task.isTerminal) task.cancel();
      results[task.id] = result;
      return;
    }
    usageTotals = usageTotals + agent.usage;
    results[task.id] = result;
    _handoffs.add(describeHandoff(task, result));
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
}
