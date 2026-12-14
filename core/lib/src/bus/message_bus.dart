import 'dart:async';

import '../rpc/message_schema.dart';

/// In-process message bus.
///
/// Master <-> sub agents communicate through this bus when running in the
/// same process, avoiding serialization overhead (requirement 2.1). The same
/// JSON-RPC schema is reused so a process boundary can be introduced later
/// without touching agent code.
class MessageBus {
  final _subscriptions = <String, List<StreamController<AgentMessage>>>{};
  final _global = <StreamController<AgentMessage>>[];
  final _history = <AgentMessage>[];

  Stream<AgentMessage> subscribe(String topic) {
    final ctrl = StreamController<AgentMessage>.broadcast();
    _subscriptions.putIfAbsent(topic, () => []).add(ctrl);
    return ctrl.stream;
  }

  Stream<AgentMessage> subscribeAll() {
    final ctrl = StreamController<AgentMessage>.broadcast();
    _global.add(ctrl);
    return ctrl.stream;
  }

  /// Publish a message. [topic] usually equals the destination agent id.
  void publish(String topic, AgentMessage message) {
    _history.add(message);
    for (final ctrl in _subscriptions[topic] ?? const []) {
      if (!ctrl.isClosed) ctrl.add(message);
    }
    for (final ctrl in _global) {
      if (!ctrl.isClosed) ctrl.add(message);
    }
  }

  List<AgentMessage> get history => List.unmodifiable(_history);

  List<AgentMessage> historyFor(String taskId) =>
      _history.where((m) => m.taskId == taskId || m.parentTaskId == taskId).toList();

  Future<void> dispose() async {
    for (final list in _subscriptions.values) {
      for (final ctrl in list) {
        await ctrl.close();
      }
    }
    for (final ctrl in _global) {
      await ctrl.close();
    }
    _subscriptions.clear();
    _global.clear();
  }
}
