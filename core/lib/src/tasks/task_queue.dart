import '../rpc/message_schema.dart';
import 'dart:collection';

import 'task.dart';

/// Schedules tasks respecting [Task.dependsOn] (2.1: auto dispatch with
/// dependency ordering; manual assignment is done by the master agent).
class TaskQueue {
  final Map<String, Task> _tasks = {};
  final Queue<String> _ready = Queue();
  final Map<String, Set<String>> _waiters = {}; // taskId -> tasks waiting on it

  void add(Task task) {
    _tasks[task.id] = task;
    if (task.dependsOn.isEmpty) {
      _ready.add(task.id);
    } else {
      for (final dep in task.dependsOn) {
        _waiters.putIfAbsent(dep, () => <String>{}).add(task.id);
      }
    }
  }

  void addAll(Iterable<Task> tasks) => tasks.forEach(add);

  /// Next task whose dependencies are all done. Returns null if blocked.
  Task? next() {
    while (_ready.isNotEmpty) {
      final id = _ready.removeFirst();
      final t = _tasks[id];
      if (t == null) continue;
      if (t.state == TaskState.pending) return t;
    }
    return null;
  }

  void complete(Task task) {
    for (final waiter in _waiters.remove(task.id) ?? const <String>{}) {
      final w = _tasks[waiter];
      if (w != null && w.dependsOn.every((d) {
        final dt = _tasks[d];
        return dt == null || dt.state == TaskState.done;
      })) {
        _ready.add(waiter);
      }
    }
  }

  void retry(Task task) {
    task.state = TaskState.pending;
    _ready.addFirst(task.id);
  }

  bool get isEmpty => _ready.isEmpty;
  bool get allDone => _tasks.values.every((t) => t.state == TaskState.done);
  List<Task> get all => _tasks.values.toList();
}
