/// 任务状态机。支持 pending/running/waiting/done/failed/cancelled，
/// 以及暂停、继续、取消、重试、重新执行。

import 'dart:async';

import '../rpc/message_schema.dart' show TaskState;

class TaskCancelledException implements Exception {
  const TaskCancelledException();
  @override
  String toString() => 'TaskCancelledException';
}

class Task {
  final String id;
  final String title;
  final String description;
  final String role;
  final List<String> dependsOn;
  final int maxRetries;

  String state;
  int retries;
  Object? result;
  String? error;
  DateTime? startedAt;
  DateTime? finishedAt;

  Completer<Object?> _done = Completer<Object?>();
  final StreamController<String> _stateChanges =
      StreamController<String>.broadcast();
  bool _cancelled = false;

  Task({
    required this.id,
    required this.title,
    required this.description,
    this.role = 'code',
    this.dependsOn = const <String>[],
    this.maxRetries = 2,
  }) : state = TaskState.pending,
        retries = 0;

  Stream<String> get onStateChanged => _stateChanges.stream;

  /// 任务完成/失败/取消时完成的 future。
  Future<Object?> get done => _done.future;

  bool get isTerminal =>
      state == TaskState.done ||
      state == TaskState.failed ||
      state == TaskState.cancelled;

  void _setState(String s) {
    state = s;
    if (!_stateChanges.isClosed) _stateChanges.add(s);
  }

  void start() {
    if (state == TaskState.cancelled) return;
    _setState(TaskState.running);
    startedAt ??= DateTime.now();
  }

  void wait() => _setState(TaskState.waiting);

  /// 暂停：从 running/pending → waiting。
  void pause() {
    if (state == TaskState.running || state == TaskState.pending) {
      _setState(TaskState.waiting);
    }
  }

  /// 继续：从 waiting → pending，由队列重新调度。
  void resume() {
    if (state == TaskState.waiting) _setState(TaskState.pending);
  }

  void complete(Object? value) {
    if (isTerminal) return;
    result = value;
    finishedAt = DateTime.now();
    _setState(TaskState.done);
    if (!_done.isCompleted) _done.complete(value);
  }

  void fail(String message) {
    if (_cancelled || isTerminal) return;
    if (retries < maxRetries) {
      retries += 1;
      _setState(TaskState.pending); // 允许重试
      return;
    }
    error = message;
    finishedAt = DateTime.now();
    _setState(TaskState.failed);
    if (!_done.isCompleted) _done.completeError(StateError(message));
  }

  void cancel() {
    if (isTerminal) return;
    _cancelled = true;
    error = 'cancelled';
    finishedAt = DateTime.now();
    _setState(TaskState.cancelled);
    if (!_done.isCompleted) {
      _done.completeError(const TaskCancelledException());
    }
  }

  /// 重新执行：清空结果，回到 pending。
  void reset() {
    _cancelled = false;
    result = null;
    error = null;
    retries = 0;
    startedAt = null;
    finishedAt = null;
    // 重建 done completer，使重试/重执行后仍能再次等待完成。
    _done = Completer<Object?>();
    _setState(TaskState.pending);
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'title': title,
        'description': description,
        'role': role,
        'depends_on': dependsOn,
        'state': state,
        'retries': retries,
        'max_retries': maxRetries,
        'error': error,
        'result': result,
        'started_at': startedAt?.toIso8601String(),
        'finished_at': finishedAt?.toIso8601String(),
      };
}
