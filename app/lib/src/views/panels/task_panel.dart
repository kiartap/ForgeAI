import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../state/app_state.dart';

/// Task area: current plan and per-task state (2.1: view responsibilities,
/// execution state, output and dependencies; cancel/pause/retry hooks).
class TaskPanel extends StatelessWidget {
  const TaskPanel({super.key});

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final tasks = state.tasks;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.all(8),
          child: Text('任务计划', style: Theme.of(context).textTheme.titleSmall),
        ),
        Expanded(
          child: tasks.isEmpty
              ? const Center(child: Text('暂无任务'))
              : ListView.builder(
                  itemCount: tasks.length,
                  itemBuilder: (context, i) {
                    final t = tasks[i];
                    final color = switch (t.state.name) {
                      'done' => Colors.green,
                      'failed' => Colors.red,
                      'cancelled' => Colors.grey,
                      'running' => Colors.blue,
                      _ => Colors.orange,
                    };
                    return ListTile(
                      dense: true,
                      leading: Icon(Icons.circle, size: 10, color: color),
                      title: Text(t.title, style: const TextStyle(fontSize: 13)),
                      subtitle: Text(
                        '${t.id} · ${t.assignee ?? 'auto'} · ${t.state.name}${t.dependsOn.isNotEmpty ? ' · 依赖: ${t.dependsOn.join(", ")}' : ''}',
                        style: const TextStyle(fontSize: 11),
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }
}