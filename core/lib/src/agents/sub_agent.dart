/// 子 Agent：负责具体任务（编码/审查/检索/命令/报错分析/构建/测试）。
///
/// 只获得完成任务所需上下文，不读取全部聊天/文件/历史。
///
/// 执行模型：
///  - 有模型配置时：将注册表中的工具（宿主内置工具 + 插件工具）以 OpenAI
///    function calling 形式提交，模型可多轮调用工具完成真实工作；
///    无工具注册时走普通补全（支持流式增量回调）。
///  - 代码类角色额外通过 [CodeTool] 把模型输出中的文件块落盘（带版本快照）。
///  - 未配置模型且没有可用工具时，明确返回失败，绝不空转“假成功”。
///  - 任务级 [ExecutionControl] 支持暂停检查点与取消（中止模型请求/工具调用）。

import 'dart:async';
import 'dart:convert';

import '../agents/agent.dart';
import '../bus/message_bus.dart';
import '../models/model_client.dart';
import '../models/context_catalog.dart';
import '../models/model_config.dart';
import '../models/model_manager.dart';
import '../plugins/agent_tool_registry.dart';
import 'prompt_hooks.dart';
import 'self_config_tools.dart';
import '../rpc/message_schema.dart';
import '../runtime/cancellation.dart';
import '../tools/logger.dart';
import '../workspace/code_tool.dart';
import '../workspace/media_tools.dart';

class SubAgent extends Agent {
  final ModelManager models;
  final Logger logger;
  final List<ToolExecutor> tools;

  /// 代码编写工具（可选）：模型生成的文件内容经它落盘。
  /// 工作区切换时可由宿主通过 [rebindCodeTool] 重新绑定。
  CodeTool? codeTool;

  /// 模型未显式指定文件时的默认目标路径。
  final String? targetPath;

  /// 工具注册中心：非空且有工具时，Agent 通过 function calling 调用工具。
  /// 可由 MasterAgent 在装配阶段延迟注入（见 attachToolRegistry）。
  AgentToolRegistry? toolRegistry;

  /// 工具回路最大轮数；<= 0 表示不限制（默认）。
  ///
  /// 不设硬上限才不会出现「任务没做完就被卡在轮数上限」；改为按「同一调用
  /// 连续重复」检测死循环，正常的长任务可以一直调用下去。
  final int maxToolRounds;

  bool get _unlimitedRounds => maxToolRounds <= 0;

  /// 提示词钩子注册中心（插件可改写 system / user 提示词）。
  PromptHookRegistry? promptHooks;

  /// 宿主提供的项目上下文（项目规约 + 仓库地图），按任务文本现场生成。
  ///
  /// 子 Agent 只拿到 title / description 时容易盲猜路径、反复乱翻文件；
  /// 注入结构总览后，它会先定位文件再动手，写盘路径也明显更准。
  String Function(String taskText)? contextProvider;

  /// 额外职责说明 / 自定义系统指令（动态创建子 Agent 时由用户填写）。
  final String customPrompt;

  /// 在派生树里的层级：主控派出的子 Agent 为 1，孙 Agent 为 2……
  int depth = 1;

  /// 允许派生到多深（由主控的 supervisor 配置注入）。
  int maxDepth = 3;

  /// 向上派活的能力（由主控注入）：把一组任务交给下层 Agent 并行执行。
  ///
  /// 为空表示这个 Agent 不允许再派生（到顶了或未装配）。
  Future<List<Map<String, dynamic>>> Function(
      List<Map<String, dynamic>> tasks)? delegateTo;

  /// 上下文来源：不继承 none / 完整上下文 full / 仅总结 summary。
  String? inheritFrom;
  String inheritMode;

  /// 从旧子 Agent 继承的总结（summary 模式只带这个；full 模式同时带历史）。
  String inheritedSummary;

  /// 该子 Agent 最近一次生成的总结。
  String selfSummary;

  /// 上下文达到阈值自动压缩后，较早对话的事实摘要（会注入系统提示词）。
  String contextSummary;

  /// 自动压缩发生次数。
  int compressionCount;

  /// 累计 token 用量（本轮执行的模型调用；上游不返回 usage 时保持 0）。
  TokenUsage usage = TokenUsage.zero;

  /// 当前执行的任务 ID（压缩等旁路事件需要带上它，前端才能归到对应任务）。
  String _activeTaskId = '';

  bool _summaryDirty;

  /// 子 Agent 自己的对话上下文（跨任务累积，可被新子 Agent 继承）。
  List<ChatMessage> contextHistory;

  SubAgent({
    required String id,
    required String role,
    required String description,
    required MessageBus bus,
    required this.models,
    required this.logger,
    String? modelConfigId,
    this.tools = const <ToolExecutor>[],
    this.codeTool,
    this.targetPath,
    this.toolRegistry,
    this.maxToolRounds = 0,
    this.promptHooks,
    this.contextProvider,
    this.customPrompt = '',
    this.inheritFrom,
    this.inheritMode = 'none',
    this.inheritedSummary = '',
    List<ChatMessage>? contextHistory,
    this.selfSummary = '',
    this.contextSummary = '',
    this.compressionCount = 0,
    bool summaryDirty = false,
  })  : _summaryDirty = summaryDirty,
        contextHistory =
            List<ChatMessage>.of(contextHistory ?? const <ChatMessage>[]),
        super(
          id: id,
          role: role,
          description: description,
          modelConfigId: modelConfigId,
          bus: bus,
        );

  /// 允许继承模式：none / full / summary。
  static const Set<String> inheritModes = <String>{'none', 'full', 'summary'};

  bool get summaryDirty => _summaryDirty;

  /// 工作区切换后重新绑定代码工具，避免继续写入旧项目目录。
  void rebindCodeTool(CodeTool? tool) {
    codeTool = tool;
  }

  /// 复制当前上下文/记忆/继承关系，仅修改职责描述或额外提示词。
  SubAgent copyWith({String? description, String? customPrompt}) => SubAgent(
        id: id,
        role: role,
        description: description ?? this.description,
        bus: bus,
        models: models,
        logger: logger,
        modelConfigId: modelConfigId,
        tools: tools,
        codeTool: codeTool,
        targetPath: targetPath,
        toolRegistry: toolRegistry,
        maxToolRounds: maxToolRounds,
        promptHooks: promptHooks,
        customPrompt: customPrompt ?? this.customPrompt,
        inheritFrom: inheritFrom,
        inheritMode: inheritMode,
        inheritedSummary: inheritedSummary,
        contextHistory: contextHistory,
        selfSummary: selfSummary,
        contextSummary: contextSummary,
        compressionCount: compressionCount,
        summaryDirty: _summaryDirty,
      );

  /// 派活工具的 schema：只有还能往下派时才下发。
  List<RegisteredTool> _hierarchyTools() {
    if (delegateTo == null || depth >= maxDepth) {
      return const <RegisteredTool>[];
    }
    return <RegisteredTool>[
      RegisteredTool(
        name: 'agent.delegate',
        pluginId: 'core:agent',
        description: '把一组子任务派给你手下的 Agent 并行执行，等它们全部做完再返回。'
            '什么时候用：一件事能拆成几块互不依赖的活（比如同时改两个模块、'
            '同时查几个来源），派出去比你自己一件件做快得多。'
            '返回每个任务的结果摘要；detail=true 时可拿到完整产出。',
        inputSchema: <String, dynamic>{
          'type': 'object',
          'properties': <String, dynamic>{
            'tasks': <String, dynamic>{
              'type': 'array',
              'description': '子任务列表，1~5 个',
              'items': <String, dynamic>{
                'type': 'object',
                'properties': <String, dynamic>{
                  'title': <String, dynamic>{'type': 'string'},
                  'description': <String, dynamic>{
                    'type': 'string',
                    'description': '自包含描述：目标、涉及文件、验收标准',
                  },
                  'role': <String, dynamic>{
                    'type': 'string',
                    'description': 'code / review / search / terminal / build / test',
                  },
                },
                'required': <String>['description'],
              },
            },
            'detail': <String, dynamic>{
              'type': 'boolean',
              'description': '是否返回完整产出，默认 false（只给摘要）',
            },
          },
          'required': <String>['tasks'],
        },
        localHandler: (Map<String, dynamic> args, {CancelToken? cancel}) async {
          // 实际执行被 execute() 拦截，这里只是兜底提示。
          return '请在 execute 内部处理';
        },
      ),
    ];
  }

  /// 执行 agent.delegate：把任务交上去，等下层并行跑完。
  Future<ToolInvocationResult> _runDelegate(
      ToolCall call, bool detail) async {
    final fn = delegateTo;
    if (fn == null) {
      return ToolInvocationResult.fail(
          '你已经到最底层了（depth ${depth}/${maxDepth}），不能再往下派活；自己做完。');
    }
    final Object? raw = call.arguments;
    final Map<String, dynamic> args =
        raw is Map ? Map<String, dynamic>.from(raw) : <String, dynamic>{};
    final Object? rawTasks = args['tasks'];
    final List<Map<String, dynamic>> tasks = <Map<String, dynamic>>[];
    if (rawTasks is List) {
      for (final Object? e in rawTasks) {
        if (e is Map) tasks.add(Map<String, dynamic>.from(e));
      }
    }
    if (tasks.isEmpty) {
      return ToolInvocationResult.fail('tasks 为空：请给出至少一个子任务 {description, role}。');
    }
    try {
      final List<Map<String, dynamic>> out = await fn(tasks);
      final List<Map<String, dynamic>> shown = <Map<String, dynamic>>[];
      for (final Map<String, dynamic> r in out) {
        final String text = (r['output'] ?? r['error'] ?? '').toString();
        shown.add(<String, dynamic>{
          'title': r['title'],
          'ok': r['ok'],
          if (!detail && text.length > 600)
            'output': '${text.substring(0, 600)}…'
          else
            'output': text,
        });
      }
      return ToolInvocationResult.success(<String, dynamic>{
        'results': shown,
        'note': '子任务已并行执行完毕；如需完整产出可以再看具体文件。',
      });
    } catch (e) {
      return ToolInvocationResult.fail('派活失败：$e');
    }
  }

  /// 统一执行工具调用：先处理 agent.* 派活工具，其余交给注册表。
  Future<List<ToolInvocationResult>> _runToolCalls(
      AgentToolRegistry reg, List<ToolCall> calls,
      {CancelToken? cancel}) async {
    final List<ToolInvocationResult?> slots =
        List<ToolInvocationResult?>.filled(calls.length, null);
    final List<int> normalIdx = <int>[];
    for (int i = 0; i < calls.length; i++) {
      final ToolCall c = calls[i];
      if (reg.resolveName(c.name) == 'agent.delegate') {
        final Object? raw = c.arguments;
        final Map<String, dynamic> args =
            raw is Map ? Map<String, dynamic>.from(raw) : <String, dynamic>{};
        slots[i] = await _runDelegate(c, args['detail'] == true);
      } else {
        normalIdx.add(i);
      }
    }
    if (normalIdx.isNotEmpty) {
      final List<ToolInvocationResult> results = await reg.invokeAll(
        normalIdx.map((int i) => calls[i]).toList(growable: false),
        cancel: cancel,
      );
      for (int k = 0; k < normalIdx.length; k++) {
        slots[normalIdx[k]] = results[k];
      }
    }
    return slots
        .map((ToolInvocationResult? r) =>
            r ?? ToolInvocationResult.fail('工具调用未执行'))
        .toList(growable: false);
  }

  /// 为一个并行任务派生隔离副本。
  ///
  /// 同一个 SubAgent 实例被两个任务同时 execute 会互相踩状态（历史、用量、
  /// 压缩摘要），所以并行批次里除第一个任务外都用副本：配置一致、id 一致
  /// （前端仍归到同一角色），但对话历史、用量、摘要各自独立。
  SubAgent forkForParallel() => SubAgent(
        id: id,
        role: role,
        description: description,
        bus: bus,
        models: models,
        logger: logger,
        modelConfigId: modelConfigId,
        tools: tools,
        codeTool: codeTool,
        targetPath: targetPath,
        toolRegistry: toolRegistry,
        maxToolRounds: maxToolRounds,
        promptHooks: promptHooks,
        contextProvider: contextProvider,
        customPrompt: customPrompt,
        inheritFrom: inheritFrom,
        inheritMode: inheritMode,
        inheritedSummary: inheritedSummary,
        // 并行任务从同一份上下文起点出发，但此后各写各的。
        contextHistory: contextHistory,
        selfSummary: selfSummary,
        contextSummary: contextSummary,
        compressionCount: compressionCount,
      )
        ..depth = depth
        ..maxDepth = maxDepth
        ..delegateTo = delegateTo;

  /// 持久化格式：包含定义、继承信息、总结与（可选的）完整上下文。
  Map<String, dynamic> toStorageJson({bool includeContext = true}) =>
      <String, dynamic>{
        'id': id,
        'role': role,
        'description': description,
        'model_config_id': modelConfigId,
        'custom_prompt': customPrompt,
        'inherit_from': inheritFrom,
        'inherit_mode': inheritMode,
        'inherited_summary': inheritedSummary,
        'self_summary': selfSummary,
        'context_summary': contextSummary,
        'compression_count': compressionCount,
        'summary_dirty': _summaryDirty,
        if (includeContext)
          'context_history':
              contextHistory.map((ChatMessage m) => m.toJson()).toList(),
      };

  /// 从持久化 JSON 恢复子 Agent；非法数据返回 null。
  static SubAgent? fromStorageJson(
    Map<String, dynamic> json, {
    required MessageBus bus,
    required ModelManager models,
    required Logger logger,
    CodeTool? codeTool,
    String? targetPath,
    AgentToolRegistry? toolRegistry,
    PromptHookRegistry? promptHooks,
  }) {
    final String id = (json['id'] ?? '').toString().trim();
    final String role = (json['role'] ?? '').toString().trim();
    final String description = (json['description'] ?? '').toString().trim();
    if (!RegExp(r'^[a-zA-Z0-9_-]{1,40}$').hasMatch(id) ||
        role.isEmpty ||
        description.isEmpty) {
      return null;
    }
    final String rawMode = (json['inherit_mode'] ?? 'none').toString().trim();
    final String mode = inheritModes.contains(rawMode) ? rawMode : 'none';
    final Object? rawHistory = json['context_history'];
    final List<ChatMessage> history = <ChatMessage>[];
    if (rawHistory is List) {
      for (final Object? e in rawHistory) {
        if (e is! Map) continue;
        try {
          history.add(ChatMessage.fromJson(Map<dynamic, dynamic>.from(e)));
        } catch (_) {
          continue;
        }
      }
    }
    final String? rawFrom =
        (json['inherit_from'] as Object?)?.toString().trim();
    final String? modelId = (json['model_config_id'] as Object?)?.toString();
    return SubAgent(
      id: id,
      role: role,
      description: description,
      bus: bus,
      models: models,
      logger: logger,
      modelConfigId:
          (modelId == null || modelId.trim().isEmpty) ? null : modelId.trim(),
      codeTool: codeTool,
      targetPath: targetPath,
      toolRegistry: toolRegistry,
      promptHooks: promptHooks,
      customPrompt: (json['custom_prompt'] ?? '').toString(),
      inheritFrom: (rawFrom == null || rawFrom.isEmpty) ? null : rawFrom,
      inheritMode: mode,
      inheritedSummary: (json['inherited_summary'] ?? '').toString(),
      contextHistory: trimMessages(history, maxTokens: 120000),
      selfSummary: (json['self_summary'] ?? '').toString(),
      contextSummary: (json['context_summary'] ?? '').toString(),
      compressionCount: (json['compression_count'] as num?)?.toInt() ?? 0,
      summaryDirty: json['summary_dirty'] == true,
    );
  }

  /// 继承旧子 Agent 的上下文或总结。[mode] 为 full / summary；需调用方先确保
  /// parent.selfSummary 已生成（[ensureSummary]）。
  void inheritFromParent(SubAgent parent, {String mode = 'summary'}) {
    if (!inheritModes.contains(mode) || mode == 'none') return;
    inheritFrom = parent.id;
    inheritMode = mode;
    if (mode == 'full') {
      contextHistory = List<ChatMessage>.of(parent.contextHistory);
      inheritedSummary = parent.selfSummary;
      contextSummary = parent.contextSummary;
      compressionCount = parent.compressionCount;
    } else {
      contextHistory = <ChatMessage>[];
      inheritedSummary = parent.selfSummary;
    }
    _summaryDirty = true;
  }

  /// 生成/刷新该子 Agent 的总结（用于被新子 Agent 继承）。
  /// 优先调用模型总结历史；模型不可用时退化为本地拼接摘要，绝不抛异常。
  Future<String> ensureSummary({bool force = false}) async {
    if (!force && !_summaryDirty && selfSummary.trim().isNotEmpty) {
      return selfSummary;
    }
    String result = '';
    final String transcript = _transcriptForSummary();
    final String? configId = modelConfigId;
    if (transcript.trim().isNotEmpty &&
        configId != null &&
        models.has(configId)) {
      String sys = '你是子 Agent 工作总结器。请把下面的工作记录压缩成简洁、可复用的总结，'
          '保留：已完成的任务、修改/创建的文件、关键决策与结论、遗留问题、下一步建议。'
          '不要编造记录里没有的内容，只输出总结正文。';
      if (promptHooks != null) {
        try {
          sys = await promptHooks!.apply('summary', sys,
              context: <String, dynamic>{'agent_id': id, 'role': role});
        } catch (_) {}
      }
      try {
        final String s =
            await models.complete(configId, transcript, systemPrompt: sys);
        result = s.trim();
      } catch (e) {
        logger.warn(id, '生成总结失败，使用本地摘要: ${Logger.redact(e.toString())}');
      }
    }
    if (result.isEmpty) result = _fallbackSummary();
    if (result.isNotEmpty) {
      selfSummary = result.length > 6000 ? result.substring(0, 6000) : result;
    }
    _summaryDirty = false;
    return selfSummary;
  }

  String _transcriptForSummary() {
    final StringBuffer sb = StringBuffer()
      ..writeln('子 Agent：$id（角色 $role）')
      ..writeln('职责：$description');
    if (inheritedSummary.trim().isNotEmpty) {
      sb.writeln('继承的旧总结：\n${inheritedSummary.trim()}');
    }
    if (contextSummary.trim().isNotEmpty) {
      sb.writeln('较早上下文压缩摘要：\n${contextSummary.trim()}');
    }
    // 取最近 24 条有效消息（历史很长时只总结最新的工作，而不是最早的）。
    final List<ChatMessage> recent = <ChatMessage>[];
    for (final ChatMessage m in contextHistory.reversed) {
      if (m.content.trim().isEmpty) continue;
      recent.add(m);
      if (recent.length >= 24) break;
    }
    for (final ChatMessage m in recent.reversed) {
      final String c = m.content.trim();
      // tool 结果通常是完整文件内容，总结时只保留短预览，避免超长。
      final String preview = c.length > 2500 ? '${c.substring(0, 2500)}…' : c;
      sb.writeln('[${m.role}] $preview');
    }
    String out = sb.toString();
    if (out.length > 24000) out = out.substring(out.length - 24000);
    return out;
  }

  String _fallbackSummary() {
    final List<String> parts = <String>[];
    for (final ChatMessage m in contextHistory.reversed) {
      if (m.role != 'assistant') continue;
      final String c = m.content.trim();
      if (c.isEmpty) continue;
      parts.add(c.length > 600 ? '${c.substring(0, 600)}…' : c);
      if (parts.length >= 4) break;
    }
    final String body = parts.reversed.join('\n');
    final String compressed = contextSummary.trim();
    final StringBuffer out = StringBuffer('职责：$description');
    if (compressed.isNotEmpty) {
      out
        ..writeln()
        ..writeln('较早上下文压缩摘要：')
        ..writeln(compressed);
    }
    if (body.isNotEmpty) {
      out
        ..writeln()
        ..writeln('最近工作摘要：')
        ..writeln(body);
    }
    final String text = out.toString().trim();
    return text.length > 3000 ? text.substring(0, 3000) : text;
  }

  ModelConfig? get _cfg =>
      modelConfigId == null ? null : models.get(modelConfigId!);

  /// 当前模型生效的最长上下文（自动识别常见模型或手动设置）。
  int get contextWindow =>
      _cfg?.effectiveContextWindow ?? ModelContextCatalog.defaultContextWindow;

  /// 上下文压缩触发比例（0.70~0.80）。
  double get contextCompressRatio => _cfg?.contextCompressRatio ?? 0.75;

  /// 上下文达到该 token 数时自动压缩较早轮次。
  int get compressAtTokens => (contextWindow * contextCompressRatio).round();

  /// 当前上下文历史估算 token 数。
  int get contextTokens => _messagesTokens(contextHistory);

  /// 按当前模型窗口/压缩阈值整理已有上下文（超过阈值时压缩较早轮次为摘要）。
  Future<void> compactContext() async {
    if (contextHistory.isEmpty) return;
    contextHistory =
        await _applyContextBudget(List<ChatMessage>.of(contextHistory));
  }

  /// 按阈值压缩 + 安全裁剪：达到最长上下文的 70%~80% 触发压缩，
  /// 把较早整轮压缩进 contextSummary，保留最近轮次。
  Future<List<ChatMessage>> _applyContextBudget(
      List<ChatMessage> history) async {
    final ModelConfig? cfg = _cfg;
    final int window =
        cfg?.effectiveContextWindow ?? ModelContextCatalog.defaultContextWindow;
    final double ratio = cfg?.contextCompressRatio ?? 0.75;
    final int trigger = (window * ratio).round();
    List<ChatMessage> out = history;
    if (_messagesTokens(out) > trigger) {
      out = await _compressHistory(out, cfg, trigger, window);
    }
    // 安全预算：给系统提示词与输出预留空间，绝不超出模型窗口。
    final int reserve = (cfg?.maxTokens ?? 4096) + 4000;
    final int maxSafe = window - reserve < 2000 ? 2000 : window - reserve;
    return trimMessages(out, maxTokens: maxSafe);
  }

  List<List<ChatMessage>> _splitTurns(List<ChatMessage> history) {
    final List<List<ChatMessage>> turns = <List<ChatMessage>>[];
    List<ChatMessage> current = <ChatMessage>[];
    for (final ChatMessage m in history) {
      if (m.role == 'user' && current.isNotEmpty) {
        turns.add(current);
        current = <ChatMessage>[];
      }
      current.add(m);
    }
    if (current.isNotEmpty) turns.add(current);
    return turns;
  }

  Future<List<ChatMessage>> _compressHistory(
    List<ChatMessage> history,
    ModelConfig? cfg,
    int trigger,
    int window,
  ) async {
    final List<List<ChatMessage>> turns = _splitTurns(history);
    if (turns.length <= 1) return history;
    final int target = ((trigger * 0.65).round()).clamp(512, window);
    int remaining = _messagesTokens(history);
    int drop = 0;
    final List<ChatMessage> dropped = <ChatMessage>[];
    while (turns.length - drop > 1 && remaining > target) {
      final List<ChatMessage> turn = turns[drop];
      dropped.addAll(turn);
      remaining -= _messagesTokens(turn);
      drop++;
    }
    if (dropped.isEmpty) return history;
    final int beforeTokens = _messagesTokens(history);
    final String summary = await _summarizeMessages(dropped, cfg);
    if (summary.trim().isNotEmpty) {
      final int afterEstimate =
          _messagesTokens(history) - _messagesTokens(dropped);
      emitStatus(_activeTaskId, TaskState.running,
          payload: <String, dynamic>{
            'activity': <String, dynamic>{
              'kind': 'compaction',
              'text': '上下文已压缩：约 $beforeTokens → ${afterEstimate < 0 ? 0 : afterEstimate} token'
                  '（丢弃较早 $drop 轮，保留最近 ${turns.length - drop} 轮）',
            }
          });
      final String old = contextSummary.trim();
      String merged = old.isEmpty ? summary.trim() : '$old\n${summary.trim()}';
      if (merged.length > 6000) {
        merged = merged.substring(merged.length - 6000);
      }
      contextSummary = merged;
    }
    compressionCount++;
    _summaryDirty = true;
    final List<ChatMessage> kept = <ChatMessage>[];
    for (int i = drop; i < turns.length; i++) {
      kept.addAll(turns[i]);
    }
    logger.info(
      id,
      'context compressed: dropped ${dropped.length} messages, '
      '${_messagesTokens(kept)} tokens left (trigger=$trigger, window=$window, '
      'ratio=${(contextCompressRatio * 100).round()}%)',
    );
    return kept;
  }

  /// 把被压缩掉的较早消息总结成事实摘要（优先模型，失败/无模型时本地摘要）。
  Future<String> _summarizeMessages(
      List<ChatMessage> messages, ModelConfig? cfg) async {
    final String fallback = _localSummaryOf(messages);
    final String? cid = modelConfigId;
    if (cid == null || !models.has(cid)) return fallback;
    final StringBuffer sb = StringBuffer();
    for (final ChatMessage m in messages) {
      final String c = m.content.trim();
      if (c.isEmpty) continue;
      final String preview = c.length > 1500 ? '${c.substring(0, 1500)}…' : c;
      sb.writeln('[${m.role}] $preview');
    }
    String transcript = sb.toString();
    if (transcript.length > 12000) {
      transcript = transcript.substring(transcript.length - 12000);
    }
    if (transcript.trim().isEmpty) return fallback;
    String sys = '你是上下文压缩器。请把即将被丢弃的较早对话压缩成简洁、可复用的事实摘要，'
        '保留：任务目标、修改/创建的文件、关键决策与结论、未完成事项与下一步建议。'
        '不要编造记录里没有的内容，只输出摘要正文。';
    if (promptHooks != null) {
      try {
        sys =
            await promptHooks!.apply('summary', sys, context: <String, dynamic>{
          'agent_id': id,
          'role': role,
          'kind': 'context_compress',
        });
      } catch (_) {}
    }
    try {
      final String raw =
          await models.complete(cid, transcript, systemPrompt: sys);
      final String trimmed = raw.trim();
      if (trimmed.isNotEmpty) {
        return trimmed.length > 1800 ? trimmed.substring(0, 1800) : trimmed;
      }
    } catch (e) {
      logger.warn(id, '上下文压缩摘要失败，使用本地摘要: ${Logger.redact(e.toString())}');
    }
    return fallback;
  }

  String _localSummaryOf(List<ChatMessage> messages) {
    final List<String> parts = <String>[];
    for (final ChatMessage m in messages.reversed) {
      if (m.role != 'assistant' && m.role != 'user') continue;
      final String c = m.content.trim();
      if (c.isEmpty) continue;
      parts.add(c.length > 500 ? '${c.substring(0, 500)}…' : c);
      if (parts.length >= 6) break;
    }
    final String out = parts.reversed.join('\n');
    return out.length > 2500 ? out.substring(out.length - 2500) : out;
  }

  Future<void> _recordToolHistory(List<ChatMessage> history) async {
    contextHistory = await _applyContextBudget(history);
    _summaryDirty = true;
    // 立即提供一份本地摘要，模型总结按需刷新（ensureSummary）。
    final String quick = _fallbackSummary();
    if (quick.isNotEmpty) selfSummary = quick;
  }

  Future<void> _appendSimpleTurn(
      String userPrompt, String assistantText) async {
    final List<ChatMessage> h = <ChatMessage>[
      ...contextHistory,
      ChatMessage('user', userPrompt),
      ChatMessage('assistant', assistantText),
    ];
    await _recordToolHistory(h);
  }

  /// 粗略 token 估算：ASCII 约 4 字符/token，非 ASCII（中文等）约 1.5 字符/token。
  static int estimateTokens(String text) {
    if (text.isEmpty) return 0;
    int ascii = 0;
    int other = 0;
    for (final int r in text.runes) {
      if (r < 128) {
        ascii++;
      } else {
        other++;
      }
    }
    return ((ascii + 3) ~/ 4) + ((other * 2 + 2) ~/ 3);
  }

  static int _messageTokens(ChatMessage m) {
    int total = 6 + estimateTokens(m.content);
    final List<ToolCall>? calls = m.toolCalls;
    if (calls != null) {
      for (final ToolCall c in calls) {
        total += 8 +
            estimateTokens(c.name) +
            estimateTokens(jsonEncode(c.arguments));
      }
    }
    return total;
  }

  static int _messagesTokens(List<ChatMessage> messages) {
    int total = 0;
    for (final ChatMessage m in messages) {
      total += _messageTokens(m);
    }
    return total;
  }

  /// 按 token 预算裁剪上下文：
  ///  - 只从 user 边界整轮丢弃，保证 assistant tool_calls 与 tool 结果成对；
  ///  - 单轮仍超预算时，优先截短非 user 的超长工具结果，保留任务目标。
  static List<ChatMessage> trimMessages(List<ChatMessage> raw,
      {required int maxTokens}) {
    if (raw.isEmpty) return <ChatMessage>[];
    final int budget = maxTokens < 512 ? 512 : maxTokens;
    int firstUser = raw.indexWhere((ChatMessage m) => m.role == 'user');
    List<ChatMessage> out =
        firstUser > 0 ? raw.sublist(firstUser) : List<ChatMessage>.of(raw);
    while (out.length > 1 && _messagesTokens(out) > budget) {
      int next = -1;
      for (int i = 1; i < out.length; i++) {
        if (out[i].role == 'user') {
          next = i;
          break;
        }
      }
      if (next < 0) break;
      out = out.sublist(next);
    }
    if (_messagesTokens(out) > budget) {
      for (int i = 0; i < out.length; i++) {
        if (_messagesTokens(out) <= budget) break;
        final ChatMessage m = out[i];
        if (m.role == 'user' || m.content.length <= 600) continue;
        String c = m.content;
        while (c.length > 600 && _messagesTokens(out) > budget) {
          c = c.substring(0, c.length ~/ 2);
          out[i] = ChatMessage(m.role, '${c}…',
              toolCalls: m.toolCalls, toolCallId: m.toolCallId);
        }
      }
    }
    return List<ChatMessage>.of(out);
  }

  /// 供 API / UI 展示的摘要信息。
  Map<String, dynamic> toJson() => <String, dynamic>{
        ...describe(),
        'inherit_from': inheritFrom,
        'inherit_mode': inheritMode,
        'has_context': contextHistory.isNotEmpty,
        'context_messages': contextHistory.length,
        'summary': selfSummary,
        'inherited_summary': inheritedSummary,
        'custom_prompt': customPrompt,
        'context_tokens': contextTokens,
        'context_window': contextWindow,
        'compress_at_tokens': compressAtTokens,
        'context_compress_ratio': contextCompressRatio,
        'compression_count': compressionCount,
        'has_context_summary': contextSummary.isNotEmpty,
      };

  /// 角色职责提示词。
  static String rolePrompt(String role) {
    switch (role) {
      case 'search':
        return '你是代码检索 Agent。使用 fs.list / fs.search / fs.read 查看项目，'
            '找出与任务直接相关的文件、符号与代码位置，给出带路径的结论。除非任务明确要求，不要修改文件。';
      case 'terminal':
        return '你是终端执行 Agent。使用 terminal.run 在项目目录执行命令完成任务，'
            '检查退出码与 stderr，并向用户总结实际发生了什么。';
      case 'build':
        return '你是构建 Agent。使用 terminal.run 执行构建命令，检查退出码与错误输出，'
            '报告构建结果；失败时分析原因并给出修复建议。';
      case 'test':
        return '你是测试 Agent。使用 terminal.run 运行测试命令，汇总通过/失败情况；'
            '失败时指出失败用例、原因与需要修改的位置。';
      case 'review':
        return '你是代码审查 Agent。阅读项目文件，审查代码的正确性、安全性与可维护性，'
            '指出具体问题并给出可执行的修改建议；若任务要求，可直接用 fs.write 修改文件。';
      case 'code':
        // 一条规则一行、可当场核对——堆成一段长句时模型会漏读后半截。
        return '你是代码编写 Agent，目标是一次交付能直接跑起来的成果。\n'
            '交付规则：\n'
            '- 动手前先看文件真实现状（fs.list / fs.read / fs.search），不要凭印象编造内容。\n'
            '- 改几行用 fs.patch（给 path + {old, new}，old 要唯一命中），整篇重写才用 fs.write。\n'
            '- fs.write / fs.create 每次都要同时给 path 与 content，缺一个直接失败。\n'
            '- path 用项目内相对路径（如 lib/main.dart），父目录不存在就先建目录或换到已存在的目录。\n'
            '- 一次写完整文件，不要留 TODO、占位符或"其余同上"。\n'
            '- 写完用 terminal.run 做语法检查或运行，看到报错就改到通过为止。\n'
            '- 界面/交互类任务要做到能点能用：完整状态、真实数据、细节到位，不要只交骨架。\n'
            '- 收尾用几句话说清改了什么、验证输出是什么、还有什么没做，然后停止调用工具。';
      default:
        return '你是 ForgeAI 子 Agent，负责「$role」类型任务。只完成 description 中要求的任务，'
            '使用可用工具真实执行并验证，不要把猜测当结果；完成后用简洁文字汇报做了什么、结果与遗留问题。';
    }
  }

  @override
  Future<AgentResult> execute(AgentTask task,
      {ExecutionControl? control}) async {
    final Stopwatch sw = Stopwatch()..start();
    final CancelToken? cancel = control?.cancelToken;
    _activeTaskId = task.id;
    usage = TokenUsage.zero;
    emitStatus(task.id, TaskState.running,
        payload: <String, dynamic>{'role': role});

    // 构造最小上下文：仅标题、描述与显式传入的上下文键。
    final Map<String, dynamic> context = <String, dynamic>{
      'title': task.title,
      'description': task.description,
      'role': task.role,
    };
    context.addAll(task.context);

    final String? configId = modelConfigId;
    Object? toolOutput;
    String? toolError;
    String? modelOutput;
    String? modelError;
    Map<String, dynamic>? applied;

    try {
      await control?.checkpoint();
    } on OperationCancelledException {
      return _cancelled(task, sw, configId);
    }

    // 任务开始前先按窗口/阈值整理已有上下文（处理继承或重启恢复的大上下文）。
    if (contextHistory.isNotEmpty) {
      try {
        await compactContext();
      } catch (e) {
        logger.warn(id, '上下文压缩失败: ${Logger.redact(e.toString())}');
      }
    }

    final bool hasTools = toolRegistry != null && toolRegistry!.count > 0;
    // 1) 有模型：调用模型生成结果（带工具时走 function calling 回路）。
    if (configId != null && models.has(configId)) {
      String prompt = const JsonEncoder.withIndent('  ').convert(context);
      // 提示词按需注入：与任务无关的说明一律不给，省下的注意力留给真正的问题。
      // 依据同 DSH 社区的实测结论——"minimal harness 下同一个模型分数更高"。
      final String taskText = '${task.title}\n${task.description}';
      bool mentions(String text, List<String> words) =>
          words.any((String w) => text.toLowerCase().contains(w));
      final String mode =
          toolRegistry?.toolMode ?? 'standard';
      final bool leanMode = mode == 'minimal';
      final bool needSelfConfig = !leanMode && mentions(taskText, <String>[
        '安装',
        '依赖',
        '命令',
        '环境',
        '缺',
        '装',
        'mcp',
        'skill',
        '技能',
        '工具',
        '打包',
        '编译',
        '运行',
        'install',
        'setup',
      ]);
      final bool needMedia = !leanMode && mentions(taskText, <String>[
        '截图',
        '图',
        '页面',
        'html',
        '网页',
        '预览',
        '样式',
        '前端',
        '你画我猜',
        'screenshot',
        'preview',
      ]);
      final StringBuffer sys = StringBuffer(rolePrompt(role));
      sys
        ..writeln()
        ..writeln('纪律：')
        ..writeln('- 不确定路径/命令就先查，不要猜。')
        ..writeln('- 同一个写法失败两次就换方案，读 stderr 的真实报错再决定。')
        ..writeln('- 汇报里写实际输出，不要把"应该可以"当结果。');
      if (needSelfConfig) {
        sys
          ..writeln('- 缺能力不要停在"做不到"：见下方自我扩展，自己补工具、补命令、补技能。')
          ..writeln()
          ..writeln(selfConfigGuide);
      }
      if (needMedia) {
        sys
          ..writeln()
          ..writeln(mediaGuide);
      }
      if (description.trim().isNotEmpty) {
        sys
          ..writeln()
          ..writeln('你的职责/专长：${description.trim()}');
      }
      if (customPrompt.trim().isNotEmpty) {
        sys
          ..writeln()
          ..writeln('额外指令（创建者指定，优先遵守）：')
          ..writeln(customPrompt.trim());
      }
      if (inheritedSummary.trim().isNotEmpty) {
        sys
          ..writeln()
          ..writeln(
              '上游任务留下的结论（背景参考；与当前任务或现场核实结果冲突时，以当前任务为准）：')
          ..writeln(inheritedSummary.trim());
      }
      final Object? handoff = task.context['handoff'];
      if (handoff is String && handoff.trim().isNotEmpty) {
        sys
          ..writeln()
          ..writeln('前序任务的实际结果（可核对的事实：改过哪些文件、跑过什么命令、成败如何。'
              '直接引用，不必重复验证；与现场实际情况冲突时以现场为准）：')
          ..writeln(handoff.trim());
      }
      if (contextSummary.trim().isNotEmpty) {
        sys
          ..writeln()
          ..writeln('较早对话已自动压缩为以下摘要（保留事实、文件与决策，当前任务优先）：')
          ..writeln(contextSummary.trim());
      }
      // 项目规约 + 仓库地图：让模型先认识这个仓库，再动手。
      // minimal 档刻意不注入：这一档就是测"模型自己摸一遍"的水平。
      if (contextProvider != null && !leanMode) {
        try {
          final String injected =
              contextProvider!('${task.title}\n${task.description}').trim();
          if (injected.isNotEmpty) {
            sys
              ..writeln()
              ..writeln(injected);
          }
        } catch (e) {
          logger.warn(id, '项目上下文生成失败: ${Logger.redact(e.toString())}');
        }
      }
      // 无工具时才需要「文件块」文本协议提示；有工具回路时追加会与 function calling
      // 冲突（模型被要求“只输出文件内容/不要解释”，反而不调用工具）。
      if (!hasTools) {
        final String? codeSys = codeTool?.systemPrompt(targetPath: targetPath);
        if (codeSys != null && codeSys.isNotEmpty) {
          sys
            ..writeln()
            ..writeln(codeSys);
        }
      }
      String baseSystem = sys.toString();
      if (promptHooks != null) {
        baseSystem = await promptHooks!.apply('system', baseSystem,
            context: <String, dynamic>{
              'agent_id': id,
              'role': role
            }).catchError((Object _) => baseSystem);
        prompt = await promptHooks!.apply('user', prompt,
            context: <String, dynamic>{
              'agent_id': id,
              'role': role,
              'title': task.title
            }).catchError((Object _) => prompt);
      }
      try {
        if (hasTools) {
          // 工具回路：把工具作为 function calling 定义提交，模型可多轮调用。
          final ToolLoopOutcome outcome = await _runToolLoop(
            taskId: task.id,
            configId: configId,
            prompt: prompt,
            systemPrompt: baseSystem,
            historyPrefix: List<ChatMessage>.of(contextHistory),
            control: control,
          );
          modelOutput = outcome.text;
          toolOutput = outcome.toolTrace.isEmpty ? null : outcome.toolTrace;
          if (outcome.history != null && outcome.history!.isNotEmpty) {
            await _recordToolHistory(outcome.history!);
          }
        } else {
          // 无工具：普通补全，支持流式增量（实时推送到消息总线）。
          modelOutput = await _completeStreaming(
            configId: configId,
            prompt: prompt,
            systemPrompt: baseSystem,
            task: task,
            control: control,
          );
          if (modelOutput.isNotEmpty)
            await _appendSimpleTurn(prompt, modelOutput);
        }
      } on OperationCancelledException {
        return _cancelled(task, sw, configId);
      } on ModelCallException catch (e) {
        if (e.cancelled) return _cancelled(task, sw, configId);
        modelError = e.toString();
      } catch (e) {
        if (cancel?.isCancelled ?? false) return _cancelled(task, sw, configId);
        modelError = e.toString();
      }
    }

    // 2) 代码工具：把模型输出真正落盘（仅当模型未通过工具写文件、且输出含文件块时）。
    // 若模型已通过工具回路（fs.write/fs.create 等）操作文件，则不再走文本块落盘，
    // 避免把最终答复误写进默认目标文件。
    bool wroteViaTools = false;
    final Object? usedTools =
        toolOutput is Map ? toolOutput['tools_used'] : null;
    if (usedTools is List) {
      for (final Object? t in usedTools) {
        if (t is Map &&
            t['ok'] == true &&
            (t['name'] == 'fs.write' || t['name'] == 'fs.create')) {
          wroteViaTools = true;
        }
      }
    }
    // 启用了工具回路时只接受显式文件块（<<<FILE:...>>> / ```path），
    // 不把普通最终答复兜底写进默认目标文件；未启用工具时维持原兜底行为。
    final bool hasExplicitBlocks = modelOutput != null &&
        codeTool != null &&
        codeTool!.parseEdits(modelOutput).isNotEmpty;
    final bool shouldApplyCodeTool = modelOutput != null &&
        codeTool != null &&
        !wroteViaTools &&
        !(cancel?.isCancelled ?? false) &&
        (hasTools ? hasExplicitBlocks : true);
    if (shouldApplyCodeTool) {
      try {
        final Map<String, dynamic> r = await codeTool!.apply(
          modelOutput,
          targetPath: hasTools ? null : targetPath,
          reason: 'agent:$role',
        );
        // 只有确实写入了文件才附带结果；未找到文件块且无默认目标时返回 applied=0。
        if ((r['applied'] as int? ?? 0) > 0) applied = r;
      } catch (e) {
        toolError = e.toString();
      }
    }

    // 3) 无模型输出且模型调用失败/未配置时：退化为本地工具执行器（若注册了）。
    if (modelOutput == null && modelError == null) {
      for (final ToolExecutor tool in tools) {
        if (!tool.canHandle(task.role)) continue;
        try {
          toolOutput = await tool.run(context);
        } catch (e) {
          toolError = e.toString();
        }
        break;
      }
    }

    if (toolError != null) {
      final String msg = toolError;
      logger.error(id, 'task ${task.id} failed: $msg');
      bus.publish(
        id,
        AgentMessage(
          taskId: task.id,
          parentTaskId: task.parentId,
          agentId: id,
          type: MessageType.error,
          state: TaskState.failed,
          payload: <String, dynamic>{'error': msg},
          trace: TaskTrace(elapsed: sw.elapsed, model: configId),
        ),
      );
      return AgentResult.failure(msg,
          trace: TaskTrace(elapsed: sw.elapsed, model: configId));
    }

    if (modelError != null && toolOutput == null) {
      final String msg = modelError;
      logger.error(id, 'task ${task.id} failed: $msg');
      bus.publish(
        id,
        AgentMessage(
          taskId: task.id,
          parentTaskId: task.parentId,
          agentId: id,
          type: MessageType.error,
          state: TaskState.failed,
          payload: <String, dynamic>{'error': msg},
          trace: TaskTrace(elapsed: sw.elapsed, model: configId),
        ),
      );
      return AgentResult.failure(msg,
          trace: TaskTrace(elapsed: sw.elapsed, model: configId));
    }

    // 没有任何实际产出：明确失败，不再伪装成功。
    if (modelOutput == null && toolOutput == null) {
      final String msg = configId == null || !models.has(configId)
          ? '未配置模型且没有可用的本地工具，无法执行角色 "$role" 的任务'
          : '模型未返回任何结果';
      logger.error(id, 'task ${task.id} failed: $msg');
      bus.publish(
        id,
        AgentMessage(
          taskId: task.id,
          parentTaskId: task.parentId,
          agentId: id,
          type: MessageType.error,
          state: TaskState.failed,
          payload: <String, dynamic>{'error': msg},
          trace: TaskTrace(elapsed: sw.elapsed, model: configId),
        ),
      );
      return AgentResult.failure(msg,
          trace: TaskTrace(elapsed: sw.elapsed, model: configId));
    }

    final Map<String, dynamic> out = <String, dynamic>{
      if (toolOutput != null) 'tool_output': toolOutput,
      if (modelOutput != null) 'model_output': modelOutput,
      if (applied != null) 'applied': applied,
      'agent_id': id,
      'role': role,
      if (!usage.isEmpty) 'usage': usage.toJson(),
    };
    bus.publish(
      id,
      AgentMessage(
        taskId: task.id,
        parentTaskId: task.parentId,
        agentId: id,
        type: MessageType.result,
        state: TaskState.done,
        payload: out,
        trace: TaskTrace(elapsed: sw.elapsed, model: configId),
      ),
    );
    logger.info(id, 'task ${task.id} done in ${sw.elapsedMilliseconds}ms');
    return AgentResult.success(out,
        trace: TaskTrace(elapsed: sw.elapsed, model: configId));
  }

  AgentResult _cancelled(AgentTask task, Stopwatch sw, String? configId) {
    logger.info(id, 'task ${task.id} cancelled');
    bus.publish(
      id,
      AgentMessage(
        taskId: task.id,
        parentTaskId: task.parentId,
        agentId: id,
        type: MessageType.cancel,
        state: TaskState.cancelled,
        payload: <String, dynamic>{'reason': 'cancelled'},
        trace: TaskTrace(elapsed: sw.elapsed, model: configId),
      ),
    );
    return AgentResult.cancelled(
        trace: TaskTrace(elapsed: sw.elapsed, model: configId));
  }

  /// 无工具时的普通补全：走流式，节流把增量预览发布到消息总线供 UI 实时显示。
  Future<String> _completeStreaming({
    required String configId,
    required String prompt,
    required String systemPrompt,
    required AgentTask task,
    ExecutionControl? control,
  }) async {
    final StringBuffer preview = StringBuffer();
    final Stopwatch sinceEmit = Stopwatch()..start();
    return models.complete(
      configId,
      prompt,
      systemPrompt: systemPrompt,
      cancel: control?.cancelToken,
      onDelta: (String delta) {
        preview.write(delta);
        if (sinceEmit.elapsedMilliseconds >= 500) {
          sinceEmit.reset();
          emitStatus(task.id, TaskState.running, payload: <String, dynamic>{
            'stream': true,
            'preview': preview.toString(),
          });
        }
      },
    );
  }

  /// 运行 function-calling 工具回路：
  /// 提交工具定义 → 模型返回 tool_calls → 路由执行 → 结果回灌 → 继续，直到
  /// 模型不再请求工具或达到轮数上限。模型不支持 tools 时降级到文本协议。
  Future<ToolLoopOutcome> _runToolLoop({
    required String taskId,
    required String configId,
    required String prompt,
    String? systemPrompt,
    List<ChatMessage> historyPrefix = const <ChatMessage>[],
    ExecutionControl? control,
  }) async {
    void emitActivity(Map<String, dynamic> activity) {
      emitStatus(taskId, TaskState.running,
          payload: <String, dynamic>{'activity': activity});
    }

    String clip(String s, int max) =>
        s.length > max ? '${s.substring(0, max)}…' : s;
    final AgentToolRegistry reg = toolRegistry!;
    // 文本协议说明只用于降级路径；function calling 主路径只需工具定义与角色提示。
    final String toolsGuide = reg.describeForPrompt();
    // 按档位披露：minimal 只给必须的几个，standard 按任务挑，full 全给。
    final List<RegisteredTool> selectedTools = <RegisteredTool>[
      ...reg.toolsForTask(prompt),
      ..._hierarchyTools(),
    ];
    // minimal 档是"测模型本身"，不给能力索引，免得又把注意力拉回工具清单。
    final String omittedTools = reg.toolMode == 'standard'
        ? reg.omittedToolNames(prompt)
        : '';
    final String systemBase = systemPrompt ?? '';
    final String effectiveSystem = omittedTools.isEmpty
        ? systemBase
        : '$systemBase\n\n本次未展开参数说明的工具（需要时直接按名调用，参数按常识填写）：'
            '$omittedTools';
    final String fallbackSystem = <String>[
      if (systemPrompt != null && systemPrompt.isNotEmpty) systemPrompt,
      if (toolsGuide.isNotEmpty) toolsGuide,
    ].join('\n\n');

    final List<Map<String, dynamic>> trace = <Map<String, dynamic>>[];

    try {
      // ---- 主路径：OpenAI function calling ----
      // 必须把原始用户需求放进 history：模型返回 tool_calls 后下一轮 prompt 置空，
      // 若 history 里没有用户消息，模型会丢失任务目标（实测会答非所问/乱改文件）。
      final List<ChatMessage> history = <ChatMessage>[
        ...historyPrefix,
        ChatMessage('user', prompt),
      ];
      String currentPrompt = '';
      // 默认不限轮数：只要模型还在推进就继续，退出靠「模型不再要工具」或用户取消。
      // 死循环保护见下方「同一调用连续失败」检测。
      String lastSig = '';
      int repeatCount = 0;
      // 输出被长度上限截断时自动续写：同一轮里最多续 2 次，拼成完整答复。
      int continues = 0;
      final StringBuffer answerBuf = StringBuffer();
      for (int round = 0; _unlimitedRounds || round < maxToolRounds; round++) {
        await control?.checkpoint();
        // 单轮工具回路内也可能累积大量工具输出：超阈值时先压缩/裁剪再请求模型。
        if (_messagesTokens(history) > compressAtTokens) {
          final List<ChatMessage> compacted =
              await _applyContextBudget(List<ChatMessage>.of(history));
          history
            ..clear()
            ..addAll(compacted);
        }
        emitActivity(<String, dynamic>{
          'kind': 'thinking',
          'round': round + 1,
          'text': '正在思考第 ${round + 1} 轮…',
        });
        // 思考与正文逐字回流：delta 事件携带「本轮累计全文」，两端 UI 直接替换
        // 同一行文本，既能看到逐字推进，又不会因丢包出现错位。
        final StringBuffer reasonBuf = StringBuffer();
        final StringBuffer contentBuf = StringBuffer();
        bool reasoningOpen = false;
        bool contentOpen = false;
        bool firstReason = true;
        bool firstContent = true;
        final Stopwatch throttle = Stopwatch()..start();
        void pushDelta(String kind, String full, {bool force = false}) {
          if (!force && throttle.elapsedMilliseconds < 220) return;
          throttle.reset();
          emitActivity(<String, dynamic>{
            'kind': kind,
            'round': round + 1,
            'text': clip(full, 6000),
          });
        }

        final CompletionResult response =
            await models.completeWithToolsStreaming(
          configId,
          currentPrompt,
          systemPrompt: effectiveSystem,
          history: history,
          tools: selectedTools
              .map((RegisteredTool t) => t.toOpenAITool())
              .toList(growable: false),
          cancel: control?.cancelToken,
          onReasoning: (String d) {
            if (!reasoningOpen) {
              reasoningOpen = true;
              emitActivity(<String, dynamic>{
                'kind': 'reasoning_start',
                'round': round + 1,
                'text': '',
              });
              throttle.reset();
            }
            reasonBuf.write(d);
            pushDelta('reasoning_delta', reasonBuf.toString(),
                force: firstReason);
            firstReason = false;
          },
          onContent: (String d) {
            if (!contentOpen) {
              contentOpen = true;
              emitActivity(<String, dynamic>{
                'kind': 'message_start',
                'round': round + 1,
                'text': '',
              });
              throttle.reset();
            }
            contentBuf.write(d);
            pushDelta('message_delta', contentBuf.toString(),
                force: firstContent);
            firstContent = false;
          },
        );
        final TokenUsage? roundUsage = response.usage;
        if (roundUsage != null && !roundUsage.isEmpty) {
          usage = usage + roundUsage;
          emitActivity(<String, dynamic>{
            'kind': 'usage',
            'round': round + 1,
            'text': '本轮 ${roundUsage.label} · 累计 ${usage.label}',
          });
        }
        if (reasoningOpen) {
          emitActivity(<String, dynamic>{
            'kind': 'reasoning',
            'round': round + 1,
            'text': clip(response.reasoning.trim(), 20000),
          });
        } else if (response.reasoning.trim().isNotEmpty) {
          emitActivity(<String, dynamic>{
            'kind': 'reasoning',
            'round': round + 1,
            'text': clip(response.reasoning.trim(), 20000),
          });
        }
        if (contentOpen || response.text.trim().isNotEmpty) {
          emitActivity(<String, dynamic>{
            'kind': 'message',
            'round': round + 1,
            'text': clip(response.text.trim(), 6000),
          });
        }
        if (!response.hasTools) {
          answerBuf.write(response.text);
          if (response.truncated && continues < 2) {
            continues += 1;
            emitActivity(<String, dynamic>{
              'kind': 'thinking',
              'round': round + 1,
              'text': '输出触发长度上限，自动续写第 $continues 次（已收 ${answerBuf.length} 字）',
            });
            history.add(ChatMessage('assistant', response.text));
            history.add(ChatMessage(
                'user',
                '你上一条回复被输出长度上限截断了。请从中断处继续输出剩余内容：'
                '不要重复已经写过的部分，不要重新开头，不要解释原因，直接接着写。'));
            currentPrompt = '';
            continue;
          }
          final String full = answerBuf.toString();
          if (continues == 0) {
            history.add(ChatMessage('assistant', response.text));
          }
          return ToolLoopOutcome(
            full,
            <String, dynamic>{
              'tools_used': trace,
              'rounds': round,
              'usage': usage.toJson(),
              'truncated': response.truncated,
              'continued': continues,
            },
            history: history,
          );
        }
        // 记录 assistant 的 tool_calls 消息，随后逐条执行并回灌 tool 结果。
        history.add(ChatMessage('assistant', response.text,
            toolCalls: response.toolCalls));
        await control?.checkpoint();
        // 模型看到的是 sanitize 后的函数名（如 fs_read），执行前映射回内部工具名（fs.read）。
        final List<ToolCall> runCalls = response.toolCalls
            .map((ToolCall c) =>
                ToolCall(c.id, reg.resolveName(c.name), c.arguments))
            .toList(growable: false);
        for (final ToolCall call in runCalls) {
          String args;
          try {
            args = jsonEncode(call.arguments);
          } catch (_) {
            args = call.arguments.toString();
          }
          emitActivity(<String, dynamic>{
            'kind': 'tool_call',
            'round': round + 1,
            'tool': call.name,
            'args': clip(args, 2000),
          });
        }
        final List<ToolInvocationResult> results = await _runToolCalls(reg, 
          runCalls,
          cancel: control?.cancelToken,
        );
        for (int i = 0; i < runCalls.length; i++) {
          final ToolCall call = runCalls[i];
          final ToolInvocationResult r = results[i];
          emitActivity(<String, dynamic>{
            'kind': 'tool_result',
            'round': round + 1,
            'tool': call.name,
            'ok': r.ok,
            'text': clip(r.ok ? r.toModelText() : (r.error ?? '执行失败'), 2000),
          });
          // 图片工具：base64 不进工具消息（会白烧几万 token），
          // 改成下一条 user 消息把图直接交给模型，工具消息只留一句说明。
          final UnwrappedImageResult unwrapped = unwrapImageResult(
            ok: r.ok,
            value: r.value,
            rawText: r.toModelText(),
          );
          history.add(ChatMessage.toolResult(call.id, unwrapped.text));
          final ChatImage? image = unwrapped.image;
          if (image != null) {
            history.add(ChatMessage(
              'user',
              '以下是 img.view 读取的图片（${image.path ?? '图片'}）。'
              '按需结合当前任务看，不要凭空描述看不到的细节。',
              images: <ChatImage>[image],
            ));
          }
          trace.add(<String, dynamic>{
            'name': call.name,
            'arguments': call.arguments,
            'ok': r.ok,
            'result': r.value,
            'error': r.error,
          });
          logger.info(id, 'tool ${call.name} -> ${r.ok ? 'ok' : r.error}');
        }
        // 死循环保护：同一批调用连续失败且参数一模一样时停下，避免无限烧 token。
        final String sig = runCalls
            .map((ToolCall c) => '${c.name}${jsonEncode(c.arguments)}')
            .join('|');
        final bool allFailed = results.isNotEmpty &&
            results.every((ToolInvocationResult r) => !r.ok);
        if (allFailed && sig == lastSig) {
          repeatCount += 1;
        } else {
          repeatCount = 0;
          lastSig = sig;
        }
        if (repeatCount >= 8) {
          const String msg = '检测到完全相同的工具调用连续失败，已停止以免死循环';
          emitActivity(<String, dynamic>{
            'kind': 'thinking',
            'round': round + 1,
            'text': msg,
          });
          history.add(ChatMessage('assistant', msg));
          return ToolLoopOutcome(
            msg,
            <String, dynamic>{'tools_used': trace, 'rounds': round},
            history: history,
          );
        }
        if (response.truncated) {
          history.add(ChatMessage(
              'user',
              '注意：上一轮输出触达长度上限，工具参数可能被截断。'
              '要写长文件请拆成多次小写入（先写骨架，再用 cat >> 追加）。'));
        }
        // 下一轮让模型基于 tool 结果继续；prompt 置空避免重复原始需求。
        currentPrompt = '';
      }
      history.add(ChatMessage('assistant', '工具调用达到上限（$maxToolRounds 轮）'));
      return ToolLoopOutcome(
        '工具调用达到上限（$maxToolRounds 轮）',
        <String, dynamic>{'tools_used': trace, 'rounds': maxToolRounds},
        history: history,
      );
    } on ModelCallException catch (e) {
      // 主动取消：向上抛出，由 execute 处理为 cancelled。
      if (e.cancelled) rethrow;
      // 降级路径：模型/服务不支持 function calling，改用文本协议解析工具指令。
      // 明确广播出来：这是能力降级（少了结构化参数校验），不是"模型突然变笨"。
      emitActivity(<String, dynamic>{
        'kind': 'thinking',
        'text': '上游不支持工具调用（${Logger.redact(e.toString())}），'
            '已降级为文本协议继续执行，能力受限',
      });
      return _runTextProtocolLoop(
        taskId: taskId,
        configId: configId,
        prompt: prompt,
        systemPrompt: fallbackSystem,
        reg: reg,
        trace: trace,
        historyPrefix: historyPrefix,
        control: control,
      );
    }
  }

  /// 文本协议降级：普通补全 + 从输出解析 <<<TOOL:...>>> 指令并执行，
  /// 把工具结果回灌进下一轮对话继续，直到模型不再请求工具或达到轮数上限。
  Future<ToolLoopOutcome> _runTextProtocolLoop({
    required String taskId,
    required String configId,
    required String prompt,
    required String systemPrompt,
    required AgentToolRegistry reg,
    required List<Map<String, dynamic>> trace,
    List<ChatMessage> historyPrefix = const <ChatMessage>[],
    ExecutionControl? control,
  }) async {
    void emitActivity(Map<String, dynamic> activity) {
      emitStatus(taskId, TaskState.running,
          payload: <String, dynamic>{'activity': activity});
    }

    String clip(String s, int max) =>
        s.length > max ? '${s.substring(0, max)}…' : s;
    final List<ChatMessage> history = <ChatMessage>[
      ...historyPrefix,
      ChatMessage('user', prompt),
    ];
    String currentPrompt = '';
    for (int round = 0; _unlimitedRounds || round < maxToolRounds; round++) {
      await control?.checkpoint();
      if (_messagesTokens(history) > compressAtTokens) {
        final List<ChatMessage> compacted =
            await _applyContextBudget(List<ChatMessage>.of(history));
        history
          ..clear()
          ..addAll(compacted);
      }
      emitActivity(<String, dynamic>{
        'kind': 'thinking',
        'round': round + 1,
        'text': '正在思考第 ${round + 1} 轮（文本协议）…',
      });
      final String text = await models.complete(
        configId,
        currentPrompt,
        systemPrompt: systemPrompt,
        history: history,
        cancel: control?.cancelToken,
      );
      final List<ToolCall> calls = AgentToolRegistry.parseTextToolCalls(text);
      if (calls.isEmpty) {
        emitActivity(<String, dynamic>{
          'kind': 'message',
          'round': round + 1,
          'text': clip(text.trim(), 2500),
        });
        history.add(ChatMessage('assistant', text));
        return ToolLoopOutcome(
          text,
          <String, dynamic>{
            'tools_used': trace,
            'rounds': round,
            'mode': 'text'
          },
          history: history,
        );
      }
      history.add(ChatMessage('assistant', text));
      await control?.checkpoint();
      for (final ToolCall call in calls) {
        String args;
        try {
          args = jsonEncode(call.arguments);
        } catch (_) {
          args = call.arguments.toString();
        }
        emitActivity(<String, dynamic>{
          'kind': 'tool_call',
          'round': round + 1,
          'tool': call.name,
          'args': clip(args, 2000),
        });
      }
      final List<ToolInvocationResult> results = await _runToolCalls(
          reg, calls,
          cancel: control?.cancelToken);
      final StringBuffer feedback = StringBuffer()..writeln('工具执行结果：');
      for (int i = 0; i < calls.length; i++) {
        final ToolCall call = calls[i];
        final ToolInvocationResult r = results[i];
        emitActivity(<String, dynamic>{
          'kind': 'tool_result',
          'round': round + 1,
          'tool': call.name,
          'ok': r.ok,
          'text': clip(r.ok ? r.toModelText() : (r.error ?? '执行失败'), 2000),
        });
        feedback.writeln('- ${call.name}: ${r.toModelText()}');
        trace.add(<String, dynamic>{
          'name': call.name,
          'arguments': call.arguments,
          'ok': r.ok,
          'result': r.value,
          'error': r.error,
        });
        logger.info(id, 'tool(text) ${call.name} -> ${r.ok ? 'ok' : r.error}');
      }
      feedback.writeln('若任务尚未完成，请继续输出下一条 <<<TOOL:...>>> 指令；完成后直接给出最终回复。');
      history.add(ChatMessage('user', feedback.toString()));
      currentPrompt = '';
    }
    history.add(ChatMessage('assistant', '工具调用达到上限（$maxToolRounds 轮）'));
    return ToolLoopOutcome(
      '工具调用达到上限（$maxToolRounds 轮）',
      <String, dynamic>{
        'tools_used': trace,
        'rounds': maxToolRounds,
        'mode': 'text'
      },
      history: history,
    );
  }
}

/// 工具回路的产出：给用户的最终文本 + 工具执行轨迹。
class ToolLoopOutcome {
  final String text;
  final Map<String, dynamic> toolTrace;

  /// 本次工具回路产生的完整对话消息（含继承的上下文前缀），用于子 Agent 记忆。
  final List<ChatMessage>? history;

  const ToolLoopOutcome(this.text, this.toolTrace, {this.history});
}

/// 本地工具执行器（由宿主注册，如 terminal/search/build 等）。
abstract class ToolExecutor {
  bool canHandle(String role);
  Future<Object?> run(Map<String, dynamic> context);
}
