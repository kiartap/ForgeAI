import '../bus/message_bus.dart';
import '../rpc/message_schema.dart';
import '../tasks/task.dart';
import 'agent.dart';
import 'tool.dart';

/// A sub agent responsible for a concrete kind of task (2.1).
///
/// The first version ships built-in roles: code, review, search, command,
/// analysis, test. Plugins can register more agent types later.
class SubAgent extends Agent {
  final ToolRegistry tools;

  SubAgent({
    required super.id,
    required super.role,
    required super.bus,
    required this.tools,
  });

  @override
  Future<Object?> execute(Task task) async {
    final stopwatch = Stopwatch()..start();
    emit(MessageType.status, TaskState.running, task.id, parentTaskId: task.parentId);

    try {
      final results = <String, Object?>[];
      for (final call in task.toolCalls) {
        final tool = tools.lookup(call.name);
        if (tool == null) {
          throw StateError('unknown tool: ${call.name}');
        }
        final r = await tool.call(call.arguments);
        if (!r.ok) throw StateError(r.error ?? 'tool ${call.name} failed');
        results.add(r.data);
      }

      final artifacts = results
          .whereType<Map<String, Object?>>()
          .map((m) => m['artifact'])
          .whereType<String>()
          .toList();

      emit(MessageType.result, TaskState.done, task.id,
          parentTaskId: task.parentId,
          payload: {'result': results, 'artifacts': artifacts},
          trace: TaskTrace(elapsed: stopwatch.elapsed, retries: task.retries));
      return results;
    } catch (e, st) {
      emit(MessageType.error, TaskState.failed, task.id,
          parentTaskId: task.parentId,
          payload: {'error': '$e'},
          trace: TaskTrace(elapsed: stopwatch.elapsed, retries: task.retries));
      rethrow;
    }
  }

  @override
  Future<Object?> cancel(Task task) async {
    emit(MessageType.cancel, TaskState.cancelled, task.id, parentTaskId: task.parentId);
    return null;
  }
}
