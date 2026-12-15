/// 进程内内存消息总线。
///
/// 主控 ↔ 子 Agent 同进程通信走此总线，避免序列化；
/// 保留全量历史用于 UI 展示与排障。跨进程/插件走 stdio/WebSocket 但共用同一 Schema。

import 'dart:async';

import '../rpc/message_schema.dart';

class MessageBus {
  final Map<String, StreamController<AgentMessage>> _channels =
      <String, StreamController<AgentMessage>>{};
  final List<AgentMessage> _history = <AgentMessage>[];

  /// 全量消息历史（只读视图）。
  List<AgentMessage> get history => List<AgentMessage>.unmodifiable(_history);

  /// 订阅某个主题（通常是 agent_id 或 'all'）。
  Stream<AgentMessage> subscribe(String topic) {
    return _controller(topic).stream;
  }

  /// 广播消息到指定主题，并同时投递到 'all' 主题。
  void publish(String topic, AgentMessage message) {
    _history.add(message);
    _emit(topic, message);
    if (topic != 'all') _emit('all', message);
  }

  void _emit(String topic, AgentMessage message) {
    final StreamController<AgentMessage>? c = _channels[topic];
    if (c != null && !c.isClosed) c.add(message);
  }

  StreamController<AgentMessage> _controller(String topic) {
    return _channels.putIfAbsent(
        topic, () => StreamController<AgentMessage>.broadcast());
  }

  /// 查询某任务相关的全部消息。
  List<AgentMessage> messagesFor(String taskId) =>
      _history.where((AgentMessage m) => m.taskId == taskId).toList();

  Future<void> dispose() async {
    for (final StreamController<AgentMessage> c in _channels.values) {
      await c.close();
    }
    _channels.clear();
  }
}
