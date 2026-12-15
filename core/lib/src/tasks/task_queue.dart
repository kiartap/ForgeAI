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

  /// 标记任务完成（兼容 tests 中手动完成场景）。
  void complete(Task task) => task.complete(task.result);

  /// 取消所有未终止任务。
  void cancelAll() {
    for (final Task t in _tasks.values) {
      if (!t.isTerminal) t.cancel();
    }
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
