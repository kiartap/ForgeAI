import 'package:material_ui/material_ui.dart';
import '../../state/app_state.dart';

/// 对话区：提交需求并展示 Agent 执行消息流。
class ConversationPanel extends StatelessWidget {
  final AppState state;
  final TextEditingController controller;
  final VoidCallback onSubmit;

  const ConversationPanel({
    super.key,
    required this.state,
    required this.controller,
    required this.onSubmit,
  });

  @override
  Widget build(BuildContext context) {
    final messages = state.messages;
    return Column(
      children: [
        Expanded(
          child: messages.isEmpty
              ? const Center(child: Text('尚无对话，输入需求开始。'))
              : ListView.builder(
                  itemCount: messages.length,
                  itemBuilder: (context, i) {
                    final m = messages[i];
                    final color = m.state == 'failed'
                        ? Colors.red
                        : m.state == 'done'
                            ? Colors.green
                            : Colors.grey;
                    return ListTile(
                      dense: true,
                      leading: Icon(Icons.circle, size: 10, color: color),
                      title: Text('[${m.type}] ${m.agentId} · ${m.state}'),
                      subtitle: Text(
                        m.payload.toString(),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                    );
                  },
                ),
        ),
        Padding(
          padding: const EdgeInsets.all(8),
          child: Row(
            children: [
              Expanded(
                child: TextField(
                  controller: controller,
                  decoration: const InputDecoration(
                    hintText: '提出开发需求…',
                    border: OutlineInputBorder(),
                  ),
                  onSubmitted: (_) => onSubmit(),
                ),
              ),
              const SizedBox(width: 8),
              ElevatedButton(onPressed: onSubmit, child: const Text('提交')),
            ],
          ),
        ),
      ],
    );
  }
}
