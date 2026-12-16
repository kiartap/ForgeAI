/// 任务状态机。支持 pending/running/waiting/done/failed/cancelled，
/// 以及暂停、继续、取消、重试、重新执行。
///
/// 暂停/取消对“运行中”的任务是协作式的：通过 [control] 的检查点与取消令牌，
/// 子 Agent 在模型轮次与工具调用之间检查状态，并可中止进行中的模型 HTTP 请求。

import 'dart:async';

import '../rpc/message_schema.dart' show TaskState;
import '../runtime/cancellation.dart';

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

  /// 规划器可选指定的子 Agent id（为空则按 role 自动选择）。
  final String? assignedAgentId;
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
  bool _inFlight = false;

  /// 执行控制：取消令牌 + 暂停检查点。任务重置时会被替换为新的实例。
  ExecutionControl _control = ExecutionControl();

  Task({
    required this.id,
    required this.title,
    required this.description,
    this.role = 'code',
    this.assignedAgentId,
    this.dependsOn = const <String>[],
    this.maxRetries = 2,
  })  : state = TaskState.pending,
        retries = 0 {
    _suppressUnhandledDone();
  }

  /// 未等待的 done future 不应该因取消/失败触发未捕获异常；
  /// 显式 await done 的调用方仍然会收到错误。
  void _suppressUnhandledDone() {
    _done.future.ignore();
  }

  ExecutionControl get control => _control;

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
    _inFlight = true;
    _setState(TaskState.running);
    startedAt ??= DateTime.now();
  }

  void wait() => _setState(TaskState.waiting);

  /// 暂停：从 running/pending → waiting。
  /// 运行中的任务会阻塞在下一个执行检查点，直到继续或取消。
  void pause() {
    if (state == TaskState.running || state == TaskState.pending) {
      _setState(TaskState.waiting);
      _control.pause();
    }
  }

  /// 继续：运行中被暂停的任务恢复到 running；尚未开始的任务回到 pending。
  void resume() {
    if (state != TaskState.waiting) return;
    _setState(_inFlight ? TaskState.running : TaskState.pending);
    _control.resume();
  }

  void complete(Object? value) {
    if (isTerminal) return;
    _inFlight = false;
    result = value;
    finishedAt = DateTime.now();
    _setState(TaskState.done);
    if (!_done.isCompleted) _done.complete(value);
  }

  void fail(String message) {
    if (_cancelled || isTerminal) return;
    _inFlight = false;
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
    _inFlight = false;
    error = 'cancelled';
    finishedAt = DateTime.now();
    _setState(TaskState.cancelled);
    // 唤醒暂停等待者并让执行中的检查点/模型请求退出。
    _control.cancel('task cancelled');
    if (!_done.isCompleted) {
      _done.completeError(const TaskCancelledException());
    }
  }

  /// 重新执行：清空结果，回到 pending。
  void reset() {
    _cancelled = false;
    _inFlight = false;
    result = null;
    error = null;
    retries = 0;
    startedAt = null;
    finishedAt = null;
    _control = ExecutionControl();
    // 重建 done completer，使重试/重执行后仍能再次等待完成。
    _done = Completer<Object?>();
    _suppressUnhandledDone();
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
