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
import '../models/model_manager.dart';
import '../plugins/agent_tool_registry.dart';
import '../rpc/message_schema.dart';
import '../runtime/cancellation.dart';
import '../tools/logger.dart';
import '../workspace/code_tool.dart';

class SubAgent extends Agent {
  final ModelManager models;
  final Logger logger;
  final List<ToolExecutor> tools;

  /// 代码编写工具（可选）：模型生成的文件内容经它落盘。
  final CodeTool? codeTool;

  /// 模型未显式指定文件时的默认目标路径。
  final String? targetPath;

  /// 工具注册中心：非空且有工具时，Agent 通过 function calling 调用工具。
  /// 可由 MasterAgent 在装配阶段延迟注入（见 attachToolRegistry）。
  AgentToolRegistry? toolRegistry;

  /// 工具回路最大轮数，防止模型无限调用工具。
  final int maxToolRounds;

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
    this.maxToolRounds = 8,
  }) : super(
          id: id,
          role: role,
          description: description,
          modelConfigId: modelConfigId,
          bus: bus,
        );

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
      default:
        return '你是代码编写 Agent。只完成 description 中要求的任务，不要探索无关文件。'
            '需要修改或新建文件时必须调用 fs.write / fs.create 真正写入磁盘（不是只回复文本），'
            '必要时用 terminal.run 验证；完成并确认写入成功后，直接用一段简短文字说明修改结果，不要再调用工具。';
    }
  }

  @override
  Future<AgentResult> execute(AgentTask task,
      {ExecutionControl? control}) async {
    final Stopwatch sw = Stopwatch()..start();
    final CancelToken? cancel = control?.cancelToken;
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

    final bool hasTools = toolRegistry != null && toolRegistry!.count > 0;
    // 1) 有模型：调用模型生成结果（带工具时走 function calling 回路）。
    if (configId != null && models.has(configId)) {
      final String prompt = const JsonEncoder.withIndent('  ').convert(context);
      final StringBuffer sys = StringBuffer(rolePrompt(role));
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
      final String baseSystem = sys.toString();
      try {
        if (hasTools) {
          // 工具回路：把工具作为 function calling 定义提交，模型可多轮调用。
          final ToolLoopOutcome outcome = await _runToolLoop(
            configId: configId,
            prompt: prompt,
            systemPrompt: baseSystem,
            control: control,
          );
          modelOutput = outcome.text;
          toolOutput = outcome.toolTrace.isEmpty ? null : outcome.toolTrace;
        } else {
          // 无工具：普通补全，支持流式增量（实时推送到消息总线）。
          modelOutput = await _completeStreaming(
            configId: configId,
            prompt: prompt,
            systemPrompt: baseSystem,
            task: task,
            control: control,
          );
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
    final Object? usedTools = toolOutput is Map ? toolOutput['tools_used'] : null;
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
          emitStatus(task.id, TaskState.running,
              payload: <String, dynamic>{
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
    required String configId,
    required String prompt,
    String? systemPrompt,
    ExecutionControl? control,
  }) async {
    final AgentToolRegistry reg = toolRegistry!;
    // 文本协议说明只用于降级路径；function calling 主路径只需工具定义与角色提示。
    final String toolsGuide = reg.describeForPrompt();
    final String effectiveSystem = systemPrompt ?? '';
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
        ChatMessage('user', prompt),
      ];
      String currentPrompt = '';
      for (int round = 0; round < maxToolRounds; round++) {
        await control?.checkpoint();
        final CompletionResult response = await models.completeWithTools(
          configId,
          currentPrompt,
          systemPrompt: effectiveSystem,
          history: history,
          tools: reg.toOpenAITools(),
          cancel: control?.cancelToken,
        );
        if (!response.hasTools) {
          return ToolLoopOutcome(
            response.text,
            <String, dynamic>{'tools_used': trace, 'rounds': round},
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
        final List<ToolInvocationResult> results = await reg.invokeAll(
          runCalls,
          cancel: control?.cancelToken,
        );
        for (int i = 0; i < runCalls.length; i++) {
          final ToolCall call = runCalls[i];
          final ToolInvocationResult r = results[i];
          final String resultText = r.toModelText();
          history.add(ChatMessage.toolResult(call.id, resultText));
          trace.add(<String, dynamic>{
            'name': call.name,
            'arguments': call.arguments,
            'ok': r.ok,
            'result': r.value,
            'error': r.error,
          });
          logger.info(id, 'tool ${call.name} -> ${r.ok ? 'ok' : r.error}');
        }
        // 下一轮让模型基于 tool 结果继续；prompt 置空避免重复原始需求。
        currentPrompt = '';
      }
      return ToolLoopOutcome(
        '工具调用达到上限（$maxToolRounds 轮）',
        <String, dynamic>{'tools_used': trace, 'rounds': maxToolRounds},
      );
    } on ModelCallException catch (e) {
      // 主动取消：向上抛出，由 execute 处理为 cancelled。
      if (e.cancelled) rethrow;
      // 降级路径：模型/服务不支持 function calling，改用文本协议解析工具指令。
      return _runTextProtocolLoop(
        configId: configId,
        prompt: prompt,
        systemPrompt: fallbackSystem,
        reg: reg,
        trace: trace,
        control: control,
      );
    }
  }

  /// 文本协议降级：普通补全 + 从输出解析 <<<TOOL:...>>> 指令并执行，
  /// 把工具结果回灌进下一轮对话继续，直到模型不再请求工具或达到轮数上限。
  Future<ToolLoopOutcome> _runTextProtocolLoop({
    required String configId,
    required String prompt,
    required String systemPrompt,
    required AgentToolRegistry reg,
    required List<Map<String, dynamic>> trace,
    ExecutionControl? control,
  }) async {
    final List<ChatMessage> history = <ChatMessage>[];
    String currentPrompt = prompt;
    for (int round = 0; round < maxToolRounds; round++) {
      await control?.checkpoint();
      final String text = await models.complete(
        configId,
        currentPrompt,
        systemPrompt: systemPrompt,
        history: history,
        cancel: control?.cancelToken,
      );
      final List<ToolCall> calls = AgentToolRegistry.parseTextToolCalls(text);
      if (calls.isEmpty) {
        return ToolLoopOutcome(
          text,
          <String, dynamic>{'tools_used': trace, 'rounds': round, 'mode': 'text'},
        );
      }
      history.add(ChatMessage('assistant', text));
      await control?.checkpoint();
      final List<ToolInvocationResult> results =
          await reg.invokeAll(calls, cancel: control?.cancelToken);
      final StringBuffer feedback = StringBuffer()..writeln('工具执行结果：');
      for (int i = 0; i < calls.length; i++) {
        final ToolCall call = calls[i];
        final ToolInvocationResult r = results[i];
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
      currentPrompt = '请基于上面的工具结果继续完成任务。';
    }
    return ToolLoopOutcome(
      '工具调用达到上限（$maxToolRounds 轮）',
      <String, dynamic>{'tools_used': trace, 'rounds': maxToolRounds, 'mode': 'text'},
    );
  }
}

/// 工具回路的产出：给用户的最终文本 + 工具执行轨迹。
class ToolLoopOutcome {
  final String text;
  final Map<String, dynamic> toolTrace;

  const ToolLoopOutcome(this.text, this.toolTrace);
}

/// 本地工具执行器（由宿主注册，如 terminal/search/build 等）。
abstract class ToolExecutor {
  bool canHandle(String role);
  Future<Object?> run(Map<String, dynamic> context);
}