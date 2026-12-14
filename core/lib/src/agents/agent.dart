import '../rpc/message_schema.dart';
import '../bus/message_bus.dart';
import '../tasks/task.dart';

/// Base class for all agents (master and sub agents).
abstract class Agent {
  final String id;
  final String role;
  final MessageBus bus;

  Agent({required this.id, required this.role, required this.bus});

  /// Handle a task dispatched to this agent. Subclasses implement the actual
  /// logic (code writing, review, file search, command run, analysis, test).
  Future<Object?> execute(Task task);

  /// Publish a status/result message on the bus following the fixed schema.
  void emit(MessageType type, TaskState state, String taskId,
      {String? parentTaskId, Map<String, Object?> payload = const {}, TaskTrace? trace}) {
    bus.publish(id, AgentMessage(
      taskId: taskId,
      parentTaskId: parentTaskId,
      agentId: id,
      type: type,
      payload: payload,
      state: state,
      trace: trace,
    ));
  }

  @override
  String toString() => 'Agent($id, $role)';
}
