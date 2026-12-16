/// 子 Agent：负责具体任务（编码/审查/检索/命令/报错分析/构建/测试）。
///
/// 只获得完成任务所需上下文，不读取全部聊天/文件/历史。

import 'dart:convert';

import '../agents/agent.dart';
import '../bus/message_bus.dart';
import '../models/model_client.dart';
import '../models/model_manager.dart';
import '../plugins/agent_tool_registry.dart';
import '../rpc/message_schema.dart';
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

  /// 插件工具注册中心：非空且有工具时，Agent 通过 function calling 调用插件工具。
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
    this.maxToolRounds = 5,
  }) : super(
          id: id,
          role: role,
          description: description,
          modelConfigId: modelConfigId,
          bus: bus,
        );

  @override
  Future<AgentResult> execute(AgentTask task) async {
    final Stopwatch sw = Stopwatch()..start();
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

    // 1) 有模型：调用模型生成结果（代码 Agent 会带系统提示引导输出文件块）。
    if (configId != null && models.has(configId)) {
      final String prompt = const JsonEncoder.withIndent('  ').convert(context);
      final String? baseSystem = codeTool?.systemPrompt(targetPath: targetPath);
      final bool hasPluginTools =
          toolRegistry != null && toolRegistry!.count > 0;
      try {
        if (hasPluginTools) {
          // 工具回路：把插件工具作为 function calling 定义提交，模型可多轮调用。
          final ToolLoopOutcome outcome = await _runToolLoop(
            configId: configId,
            prompt: prompt,
            systemPrompt: baseSystem,
          );
          modelOutput = outcome.text;
          toolOutput = outcome.toolTrace.isEmpty ? null : outcome.toolTrace;
        } else {
          modelOutput = await models.complete(
            configId,
            prompt,
            systemPrompt: baseSystem,
          );
        }
      } catch (e) {
        modelError = e.toString();
      }
    }

    // 2) 代码工具：把模型输出真正落盘（这是"AI 写代码"的关键一步）。
    if (modelOutput != null && codeTool != null) {
      try {
        applied = await codeTool!.apply(
          modelOutput,
          targetPath: targetPath,
          reason: 'agent:$role',
        );
      } catch (e) {
        toolError = e.toString();
      }
    }

    // 3) 无模型输出时，退化为本地工具执行（命令/检索等）。
    if (modelOutput == null) {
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
    // 注意：工具回路写入的 toolOutput（工具执行轨迹）在此保留，不被清空。

    if (toolError != null ||
        (modelError != null && modelOutput == null && toolOutput == null)) {
      final String msg = modelError ?? toolError ?? 'execution failed';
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
}

/// 工具回路的产出：给用户的最终文本 + 工具执行轨迹。
class ToolLoopOutcome {
  final String text;
  final Map<String, dynamic> toolTrace;

  const ToolLoopOutcome(this.text, this.toolTrace);
}

extension _ToolLoop on SubAgent {
  /// 运行 function-calling 工具回路：
  /// 提交工具定义 → 模型返回 tool_calls → 路由插件执行 → 结果回灌 → 继续，直到
  /// 模型不再请求工具或达到轮数上限。模型不支持 tools 时降级到文本协议。
  Future<ToolLoopOutcome> _runToolLoop({
    required String configId,
    required String prompt,
    String? systemPrompt,
  }) async {
    final AgentToolRegistry reg = toolRegistry!;
    final String toolsGuide = reg.describeForPrompt();
    final String effectiveSystem = <String>[
      if (systemPrompt != null && systemPrompt.isNotEmpty) systemPrompt,
      if (toolsGuide.isNotEmpty) toolsGuide,
    ].join('\n\n');

    final List<Map<String, dynamic>> trace = <Map<String, dynamic>>[];

    try {
      // ---- 主路径：OpenAI function calling ----
      final List<ChatMessage> history = <ChatMessage>[];
      String currentPrompt = prompt;
      for (int round = 0; round < maxToolRounds; round++) {
        final CompletionResult response = await models.completeWithTools(
          configId,
          currentPrompt,
          systemPrompt: effectiveSystem,
          history: history,
          tools: reg.toOpenAITools(),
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
        final List<ToolInvocationResult> results =
            await reg.invokeAll(response.toolCalls);
        for (int i = 0; i < response.toolCalls.length; i++) {
          final ToolCall call = response.toolCalls[i];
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
    } on ModelCallException catch (_) {
      // 降级路径：模型/服务不支持 function calling，改用文本协议解析工具指令。
      return _runTextProtocolLoop(
        configId: configId,
        prompt: prompt,
        systemPrompt: effectiveSystem,
        reg: reg,
        trace: trace,
      );
    }
  }

  /// 文本协议降级：普通补全 + 从输出解析 <<<TOOL:...>>> 指令并执行。
  Future<ToolLoopOutcome> _runTextProtocolLoop({
    required String configId,
    required String prompt,
    required String systemPrompt,
    required AgentToolRegistry reg,
    required List<Map<String, dynamic>> trace,
  }) async {
    String text = await models.complete(
      configId,
      prompt,
      systemPrompt: systemPrompt,
    );
    final List<ToolCall> calls = AgentToolRegistry.parseTextToolCalls(text);
    if (calls.isEmpty) {
      return ToolLoopOutcome(
        text,
        <String, dynamic>{'tools_used': trace, 'rounds': 0},
      );
    }
    final List<ToolInvocationResult> results = await reg.invokeAll(calls);
    final StringBuffer summary = StringBuffer()
      ..writeln(text.replaceAll(RegExp(r'<<<TOOL:.*?>>>', dotAll: true), '').trim())
      ..writeln('工具执行结果：');
    for (int i = 0; i < calls.length; i++) {
      final ToolCall call = calls[i];
      final ToolInvocationResult r = results[i];
      summary.writeln('- ${call.name}: ${r.toModelText()}');
      trace.add(<String, dynamic>{
        'name': call.name,
        'arguments': call.arguments,
        'ok': r.ok,
        'result': r.value,
        'error': r.error,
      });
    }
    return ToolLoopOutcome(
      summary.toString(),
      <String, dynamic>{'tools_used': trace, 'rounds': 1, 'mode': 'text'},
    );
  }
}

/// 本地工具执行器（由宿主注册，如 terminal/search/build 等）。
abstract class ToolExecutor {
  bool canHandle(String role);
  Future<Object?> run(Map<String, dynamic> context);
}
