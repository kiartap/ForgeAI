/// 子 Agent：负责具体任务（编码/审查/检索/命令/报错分析/构建/测试）。
///
/// 只获得完成任务所需上下文，不读取全部聊天/文件/历史。

import 'dart:convert';

import '../agents/agent.dart';
import '../bus/message_bus.dart';
import '../models/model_manager.dart';
import '../rpc/message_schema.dart';
import '../tools/logger.dart';

class SubAgent extends Agent {
  final ModelManager models;
  final Logger logger;
  final List<ToolExecutor> tools;

  SubAgent({
    required String id,
    required String role,
    required String description,
    required MessageBus bus,
    required this.models,
    required this.logger,
    String? modelConfigId,
    this.tools = const <ToolExecutor>[],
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

    // 若无模型，退化为本地工具执行（如命令/检索），保证无网络也能工作。
    Object? toolOutput;
    String? toolError;
    for (final ToolExecutor tool in tools) {
      if (!tool.canHandle(task.role)) continue;
      try {
        toolOutput = await tool.run(context);
      } catch (e) {
        toolError = e.toString();
      }
      break;
    }

    final String? configId = modelConfigId;
    Object? modelOutput;
    String? modelError;
    if (configId != null && models.has(configId)) {
      final String prompt = const JsonEncoder.withIndent('  ').convert(context);
      try {
        modelOutput = await models.complete(configId, prompt);
      } catch (e) {
        modelError = e.toString();
      }
    }

    if (toolError != null || (modelError != null && toolOutput == null)) {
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
