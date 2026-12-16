/// Agent 之间统一使用的固定消息 Schema。
///
/// 必含字段：task_id / parent_task_id / agent_id / type / payload / state / trace。
/// type: plan | dispatch | result | status | error | cancel
/// state: pending | running | waiting | done | failed | cancelled

import 'dart:convert';

class MessageType {
  static const String plan = 'plan';
  static const String dispatch = 'dispatch';
  static const String result = 'result';
  static const String status = 'status';
  static const String error = 'error';
  static const String cancel = 'cancel';

  static const List<String> all = <String>[
    plan,
    dispatch,
    result,
    status,
    error,
    cancel
  ];
}

class TaskState {
  static const String pending = 'pending';
  static const String running = 'running';
  static const String waiting = 'waiting';
  static const String done = 'done';
  static const String failed = 'failed';
  static const String cancelled = 'cancelled';

  static const List<String> all = <String>[
    pending,
    running,
    waiting,
    done,
    failed,
    cancelled
  ];

  static bool isTerminal(String s) =>
      s == done || s == failed || s == cancelled;
}

/// 执行轨迹：耗时、模型、重试次数。
class TaskTrace {
  final Duration? elapsed;
  final String? model;
  final int retries;

  const TaskTrace({this.elapsed, this.model, this.retries = 0});

  TaskTrace copyWith({Duration? elapsed, String? model, int? retries}) {
    return TaskTrace(
      elapsed: elapsed ?? this.elapsed,
      model: model ?? this.model,
      retries: retries ?? this.retries,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'elapsed_ms': elapsed?.inMilliseconds,
        'model': model,
        'retries': retries,
      };

  factory TaskTrace.fromJson(Map<String, dynamic> json) {
    final Object? ms = json['elapsed_ms'];
    return TaskTrace(
      elapsed: ms is num ? Duration(milliseconds: ms.toInt()) : null,
      model: json['model'] as String?,
      retries: (json['retries'] as num?)?.toInt() ?? 0,
    );
  }
}

/// 统一 Agent 消息。
class AgentMessage {
  final String taskId;
  final String? parentTaskId;
  final String agentId;
  final String type;
  final Map<String, dynamic> payload;
  final String state;
  final TaskTrace trace;
  final DateTime timestamp;

  AgentMessage({
    required this.taskId,
    this.parentTaskId,
    required this.agentId,
    required this.type,
    Map<String, dynamic>? payload,
    this.state = TaskState.pending,
    TaskTrace? trace,
    DateTime? timestamp,
  })  : payload = payload ?? <String, dynamic>{},
        trace = trace ?? const TaskTrace(),
        timestamp = timestamp ?? DateTime.now();

  Map<String, dynamic> toJson() => <String, dynamic>{
        'task_id': taskId,
        'parent_task_id': parentTaskId,
        'agent_id': agentId,
        'type': type,
        'payload': payload,
        'state': state,
        'trace': trace.toJson(),
        'timestamp': timestamp.toIso8601String(),
      };

  factory AgentMessage.fromJson(Map<String, dynamic> json) {
    final Object? traceVal = json['trace'];
    final Object? ts = json['timestamp'];
    return AgentMessage(
      taskId: json['task_id'] as String? ?? '',
      parentTaskId: json['parent_task_id'] as String?,
      agentId: json['agent_id'] as String? ?? '',
      type: json['type'] as String? ?? MessageType.status,
      payload: json['payload'] is Map
          ? Map<String, dynamic>.from(json['payload'] as Map)
          : <String, dynamic>{},
      state: json['state'] as String? ?? TaskState.pending,
      trace: traceVal is Map
          ? TaskTrace.fromJson(Map<String, dynamic>.from(traceVal))
          : const TaskTrace(),
      timestamp: ts is String
          ? DateTime.tryParse(ts) ?? DateTime.now()
          : DateTime.now(),
    );
  }

  static AgentMessage fromJsonString(String text) =>
      AgentMessage.fromJson(Map<String, dynamic>.from(jsonDecode(text) as Map));

  String toJsonString() => jsonEncode(toJson());

  AgentMessage copyWith({
    String? state,
    Map<String, dynamic>? payload,
    TaskTrace? trace,
    String? type,
  }) {
    return AgentMessage(
      taskId: taskId,
      parentTaskId: parentTaskId,
      agentId: agentId,
      type: type ?? this.type,
      payload: payload ?? this.payload,
      state: state ?? this.state,
      trace: trace ?? this.trace,
      timestamp: timestamp,
    );
  }
}
