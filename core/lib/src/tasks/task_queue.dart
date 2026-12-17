/// 依赖调度任务队列。
///
/// 只返回依赖已完成（done）且处于 pending 的任务；waiting（暂停）不会被调度。

import 'task.dart';
import '../rpc/message_schema.dart' show TaskState;

class TaskQueue {
  final Map<String, Task> _tasks = <String, Task>{};
  final List<String> _order = <String>[];

  void add(Task task) {
    if (_tasks.containsKey(task.id)) {
      throw ArgumentError('duplicate task id: ${task.id}');
    }
    _tasks[task.id] = task;
    _order.add(task.id);
  }

  void addAll(Iterable<Task> tasks) {
    for (final Task t in tasks) {
      add(t);
    }
  }

  Task? get(String id) => _tasks[id];

  List<Task> get tasks =>
      _order.map((String id) => _tasks[id]!).toList(growable: false);

  bool get allDone => _tasks.values.every((Task t) => t.isTerminal);

  /// 取下一个可执行任务（依赖全部 done 且自身 pending）。
  Task? next() {
    for (final Task t in tasks) {
      if (t.state != TaskState.pending) continue;
      bool ready = true;
      for (final String dep in t.dependsOn) {
        final Task? d = _tasks[dep];
        if (d == null || d.state != TaskState.done) {
          ready = false;
          break;
        }
      }
      if (ready) return t;
    }
    return null;
  }

  /// 取一批就绪任务（依赖全 done、自身 pending），最多 [limit] 个。
  ///
  /// 并行调度靠它：同一层无依赖的任务可以同时开跑。
  List<Task> readyBatch({int limit = 1}) {
    final List<Task> out = <Task>[];
    if (limit <= 0) return out;
    for (final Task t in tasks) {
      if (out.length >= limit) break;
      if (t.state != TaskState.pending) continue;
      bool ready = true;
      for (final String dep in t.dependsOn) {
        final Task? d = _tasks[dep];
        if (d == null || d.state != TaskState.done) {
          ready = false;
          break;
        }
      }
      if (ready) out.add(t);
    }
    return out;
  }

  /// 标记任务完成（兼容 tests 中手动完成场景）。
  void complete(Task task) => task.complete(task.result);

  /// 取消所有未终止任务。
  void cancelAll() {
    for (final Task t in _tasks.values) {
      if (!t.isTerminal) t.cancel();
    }
  }

  /// 暂停单个任务（running/pending → waiting）。返回是否找到该任务。
  bool pause(String id) {
    final Task? t = _tasks[id];
    if (t == null || t.isTerminal) return false;
    t.pause();
    return true;
  }

  /// 继续单个任务（waiting → pending，可由 next() 重新调度）。
  bool resume(String id) {
    final Task? t = _tasks[id];
    if (t == null) return false;
    t.resume();
    return t.state == TaskState.pending;
  }

  /// 取消单个未终止任务。
  bool cancel(String id) {
    final Task? t = _tasks[id];
    if (t == null || t.isTerminal) return false;
    t.cancel();
    return true;
  }

  /// 重试单个失败任务：回到 pending 并清零重试计数，可再次调度。
  bool retry(String id) {
    final Task? t = _tasks[id];
    if (t == null) return false;
    if (t.state == TaskState.failed || t.state == TaskState.cancelled) {
      t.reset();
      return true;
    }
    return false;
  }

  /// 重新执行单个任务（无论当前状态，回到 pending）。
  bool rerun(String id) {
    final Task? t = _tasks[id];
    if (t == null) return false;
    t.reset();
    return true;
  }

  /// 检测依赖环，返回构成环的任务 id 列表（空表示无环）。
  List<String> detectCycle() {
    const String visiting = 'visiting';
    const String visited = 'visited';
    final Map<String, String> marks = <String, String>{};
    final List<String> stack = <String>[];

    bool dfs(String id) {
      marks[id] = visiting;
      stack.add(id);
      final Task? t = _tasks[id];
      if (t != null) {
        for (final String dep in t.dependsOn) {
          if (!_tasks.containsKey(dep)) continue;
          if (marks[dep] == visiting) return true;
          if (marks[dep] != visited && dfs(dep)) return true;
        }
      }
      stack.removeLast();
      marks[id] = visited;
      return false;
    }

    for (final String id in _order) {
      if (marks[id] != visited && dfs(id)) {
        return List<String>.from(stack);
      }
    }
    return <String>[];
  }
}
