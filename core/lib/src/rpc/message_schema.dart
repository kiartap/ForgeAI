/// Fixed message schema shared by all agents (requirements 2.1).
library;

enum MessageType { plan, dispatch, result, status, error, cancel }

enum TaskState { pending, running, done, failed, cancelled }

class AgentMessage {
  final String taskId;
  final String? parentTaskId;
  final String agentId;
  final MessageType type;
  final Map<String, Object?> payload;
  final TaskState state;
  final TaskTrace trace;
  final DateTime timestamp;

  AgentMessage({
    required this.taskId,
    this.parentTaskId,
    required this.agentId,
    required this.type,
    this.payload = const {},
    required this.state,
    TaskTrace? trace,
    DateTime? timestamp,
  })  : trace = trace ?? TaskTrace(),
        timestamp = timestamp ?? DateTime.now();

  factory AgentMessage.fromJson(Map<String, Object?> json) => AgentMessage(
        taskId: json['task_id'] as String,
        parentTaskId: json['parent_task_id'] as String?,
        agentId: json['agent_id'] as String,
        type: MessageType.values.byName(json['type'] as String),
        payload: Map<String, Object?>.from(json['payload'] as Map? ?? const {}),
        state: TaskState.values.byName(json['state'] as String),
        trace: json['trace'] is Map
            ? TaskTrace.fromJson(Map<String, Object?>.from(json['trace'] as Map))
            : null,
        timestamp: json['timestamp'] != null
            ? DateTime.parse(json['timestamp'] as String)
            : null,
      );

  Map<String, Object?> toJson() => {
        'task_id': taskId,
        if (parentTaskId != null) 'parent_task_id': parentTaskId,
        'agent_id': agentId,
        'type': type.name,
        'payload': payload,
        'state': state.name,
        'trace': trace.toJson(),
        'timestamp': timestamp.toIso8601String(),
      };

  @override
  String toString() => 'AgentMessage($type $state $taskId from $agentId)';
}

class TaskTrace {
  final Duration? elapsed;
  final String? model;
  final int retries;

  TaskTrace({this.elapsed, this.model, this.retries = 0});

  factory TaskTrace.fromJson(Map<String, Object?> json) => TaskTrace(
        elapsed: json['elapsed_ms'] != null ? Duration(milliseconds: json['elapsed_ms'] as int) : null,
        model: json['model'] as String?,
        retries: json['retries'] as int? ?? 0,
      );

  Map<String, Object?> toJson() => {
        if (elapsed != null) 'elapsed_ms': elapsed!.inMilliseconds,
        if (model != null) 'model': model,
        'retries': retries,
      };
}
