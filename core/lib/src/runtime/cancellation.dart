/// 取消与暂停控制。
///
/// - [CancelToken]：可从外部取消的令牌；可注册回调（例如中止 HTTP 请求），
///   等待中的协程可通过 [throwIfCancelled] 快速退出。
/// - [ExecutionControl]：任务级执行控制，组合取消令牌与暂停检查点：
///   子 Agent 在每轮模型调用 / 每次工具调用前 `await checkpoint()`，
///   若任务处于暂停则阻塞等待继续；若被取消则抛出 [TaskCancelledException]。
///
/// 说明：`TaskCancelledException` 定义在 tasks/task.dart 中，这里用通用的
/// [OperationCancelledException]，Task 层做适配转换。

import 'dart:async';

class OperationCancelledException implements Exception {
  final String message;
  const OperationCancelledException([this.message = 'cancelled']);
  @override
  String toString() => 'OperationCancelledException: $message';
}

class CancelToken {
  bool _cancelled = false;
  String _reason = '';
  final List<void Function()> _listeners = <void Function()>[];

  bool get isCancelled => _cancelled;
  String get reason => _reason;

  /// 注册取消回调；若已取消则立即同步执行。
  void onCancel(void Function() listener) {
    if (_cancelled) {
      try {
        listener();
      } catch (_) {}
      return;
    }
    _listeners.add(listener);
  }

  void removeOnCancel(void Function() listener) => _listeners.remove(listener);

  /// 触发取消（幂等）。回调抛出的异常会被吞掉，不影响其它回调。
  void cancel([String reason = '']) {
    if (_cancelled) return;
    _cancelled = true;
    _reason = reason;
    final List<void Function()> ls = List<void Function()>.from(_listeners);
    _listeners.clear();
    for (final void Function() l in ls) {
      try {
        l();
      } catch (_) {}
    }
  }

  void throwIfCancelled() {
    if (_cancelled) throw OperationCancelledException(_reason);
  }
}

/// 任务级执行控制：取消 + 暂停检查点。
class ExecutionControl {
  final CancelToken cancelToken;

  bool _paused = false;
  Completer<void>? _resume;

  ExecutionControl({CancelToken? cancelToken})
      : cancelToken = cancelToken ?? CancelToken();

  bool get isCancelled => cancelToken.isCancelled;
  bool get isPaused => _paused;

  /// 暂停：后续 [checkpoint] 会阻塞，直到 [resume] 或取消。
  void pause() {
    if (_paused) return;
    _paused = true;
    _resume = Completer<void>();
  }

  /// 继续：释放被 [checkpoint] 阻塞的等待者。
  void resume() {
    if (!_paused) return;
    _paused = false;
    final Completer<void>? c = _resume;
    _resume = null;
    if (c != null && !c.isCompleted) c.complete();
  }

  /// 取消：唤醒暂停等待者并让 checkpoint 抛出取消异常。
  void cancel([String reason = '']) {
    cancelToken.cancel(reason);
    final Completer<void>? c = _resume;
    _resume = null;
    _paused = false;
    if (c != null && !c.isCompleted) c.complete();
  }

  /// 检查点：已取消则抛出 [OperationCancelledException]；暂停中则等待继续。
  Future<void> checkpoint() async {
    cancelToken.throwIfCancelled();
    while (_paused) {
      final Completer<void>? c = _resume;
      if (c != null) await c.future;
      cancelToken.throwIfCancelled();
    }
  }
}
