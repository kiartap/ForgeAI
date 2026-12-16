/// Agent 抽象。

import '../bus/message_bus.dart';
import '../rpc/message_schema.dart';
import '../runtime/cancellation.dart';

abstract class Agent {
  final String id;
  final String role;
  final String description;
  final String? modelConfigId;
  final MessageBus bus;

  Agent({
    required this.id,
    required this.role,
    required this.description,
    this.modelConfigId,
    required this.bus,
  });

  /// 执行一个任务，返回结构化结果。
  ///
  /// [control] 为任务级执行控制（取消令牌 + 暂停检查点）；调用方可省略。
  Future<AgentResult> execute(AgentTask task, {ExecutionControl? control});

  Map<String, dynamic> describe() => <String, dynamic>{
        'id': id,
        'role': role,
        'description': description,
        'model_config_id': modelConfigId,
      };

  void emitStatus(String taskId, String state, {Map<String, dynamic>? payload}) {
    bus.publish(
      id,
      AgentMessage(
        taskId: taskId,
        agentId: id,
        type: MessageType.status,
        state: state,
        payload: payload,
      ),
    );
  }
}

/// Agent 的最小任务输入。
class AgentTask {
  final String id;
  final String? parentId;
  final String title;
  final String description;
  final String role;
  final Map<String, dynamic> context;

  AgentTask({
    required this.id,
    this.parentId,
    required this.title,
    required this.description,
    required this.role,
    Map<String, dynamic>? context,
  }) : context = context ?? <String, dynamic>{};
}

/// Agent 执行结果。
class AgentResult {
  final bool ok;
  final String state;
  final Map<String, dynamic> output;
  final String? error;
  final TaskTrace trace;

  AgentResult({
    required this.ok,
    required this.state,
    Map<String, dynamic>? output,
    this.error,
    TaskTrace? trace,
  })  : output = output ?? <String, dynamic>{},
        trace = trace ?? const TaskTrace();

  factory AgentResult.success(Map<String, dynamic> output,
          {TaskTrace? trace}) =>
      AgentResult(
          ok: true, state: TaskState.done, output: output, trace: trace);

  factory AgentResult.failure(String error, {TaskTrace? trace}) =>
      AgentResult(
          ok: false, state: TaskState.failed, error: error, trace: trace);

  factory AgentResult.cancelled({TaskTrace? trace}) => AgentResult(
      ok: false, state: TaskState.cancelled, error: 'cancelled', trace: trace);
}