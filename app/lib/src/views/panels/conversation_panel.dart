import 'package:flutter/material.dart';
import 'package:flutter_markdown/flutter_markdown.dart';
import 'package:provider/provider.dart';

import '../../state/app_state.dart';

/// Conversation area: agent messages streamed from the message bus (2.1:
/// users see each agent's duty, status, output and dependencies).
class ConversationPanel extends StatelessWidget {
  const ConversationPanel({super.key});

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final messages = state.messages;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.all(8),
          child: Text('对话 / Agent 执行过程',
              style: Theme.of(context).textTheme.titleSmall),
        ),
        Expanded(
          child: messages.isEmpty
              ? const Center(child: Text('暂无消息。提交需求后，主控 Agent 会拆解任务并派发给子 Agent。'))
              : ListView.builder(
                  itemCount: messages.length,
                  itemBuilder: (context, i) {
                    final msg = messages[i];
                    return _MessageTile(msg: msg);
                  },
                ),
        ),
      ],
    );
  }
}

class _MessageTile extends StatelessWidget {
  final dynamic msg;
  const _MessageTile({required this.msg});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final stateName = msg.state.name;
    final color = switch (stateName) {
      'done' => Colors.green,
      'failed' => Colors.red,
      'cancelled' => Colors.grey,
      'running' => Colors.blue,
      _ => Colors.orange,
    };

    final body = msg.payload.toString();

    return Card(
      margin: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      child: ListTile(
        dense: true,
        leading: CircleAvatar(
          backgroundColor: color.withValues(alpha: 0.2),
          child: Text(msg.agentId.substring(0, 1).toUpperCase(),
              style: TextStyle(color: color, fontSize: 12)),
        ),
        title: Row(
          children: [
            Text('${msg.agentId} · ${msg.type.name}',
                style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
            const SizedBox(width: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
              decoration: BoxDecoration(
                color: color.withValues(alpha: 0.15),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(stateName, style: TextStyle(color: color, fontSize: 11)),
            ),
          ],
        ),
        subtitle: MarkdownBody(data: '`${msg.taskId}` — $body', styleSheet: MarkdownStyleSheet(fontSize: 12)),
      ),
    );
  }
}