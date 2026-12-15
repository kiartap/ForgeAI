/// 子 Agent：负责具体任务（编码/审查/检索/命令/报错分析/构建/测试）。
///
/// 只获得完成任务所需上下文，不读取全部聊天/文件/历史。

import 'dart:convert';

import '../agents/agent.dart';
import '../bus/message_bus.dart';
import '../models/model_manager.dart';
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
      try {
        modelOutput = await models.complete(
          configId,
          prompt,
          systemPrompt: codeTool?.systemPrompt(targetPath: targetPath),
        );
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
    } else {
      toolOutput = null;
    }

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

/// 本地工具执行器（由宿主注册，如 terminal/search/build 等）。
abstract class ToolExecutor {
  bool canHandle(String role);
  Future<Object?> run(Map<String, dynamic> context);
}
