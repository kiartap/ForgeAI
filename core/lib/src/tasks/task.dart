import 'dart:async';

import '../rpc/message_schema.dart';

/// A unit of work dispatched by the master agent to a sub agent.
class Task {
  final String id;
  final String? parentId;
  final String title;
  final String description;
  final List<String> dependsOn;
  final List<ToolCall> toolCalls;
  final String? assignee;

  TaskState state;
  Object? result;
  String? error;
  final List<String> artifacts = [];
  final _completer = Completer<Object?>();
  int retries = 0;

  Task({
    required this.id,
    this.parentId,
    required this.title,
    required this.description,
    this.dependsOn = const [],
    this.toolCalls = const [],
    this.assignee,
    this.state = TaskState.pending,
  });

  Future<Object?> get done => _completer.future;

  void start() {
    state = TaskState.running;
    if (!_completer.isCompleted) {}
  }

  void complete([Object? value]) {
    state = TaskState.done;
    result = value;
    if (!_completer.isCompleted) _completer.complete(value);
  }

  void fail(String message) {
    state = TaskState.failed;
    error = message;
    if (!_completer.isCompleted) _completer.completeError(TaskFailedException(message));
  }

  void cancel() {
    state = TaskState.cancelled;
    if (!_completer.isCompleted) {
      _completer.completeError(TaskCancelledException(id));
    }
  }
}

class ToolCall {
  final String name;
  final Map<String, Object?> arguments;
  ToolCall(this.name, this.arguments);
}

class TaskFailedException implements Exception {
  final String message;
  TaskFailedException(this.message);
  @override
  String toString() => 'TaskFailedException: $message';
}

class TaskCancelledException implements Exception {
  final String taskId;
  TaskCancelledException(this.taskId);
  @override
  String toString() => 'TaskCancelledException: $taskId';
}
