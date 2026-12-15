import 'package:material_ui/material_ui.dart';
import 'package:forgeai_core/forgeai_core.dart' as core;
import '../../state/app_state.dart';

/// 任务区：展示计划任务状态，支持暂停/继续/取消/重试。
class TaskPanel extends StatelessWidget {
  final AppState state;
  const TaskPanel({super.key, required this.state});

  @override
  Widget build(BuildContext context) {
    final List<core.Task> tasks = state.tasks;
    if (tasks.isEmpty) {
      return const Center(child: Text('尚无任务。提交需求后显示执行计划。'));
    }
    return ListView.builder(
      itemCount: tasks.length,
      itemBuilder: (context, i) {
        final t = tasks[i];
        return Card(
          margin: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          child: ListTile(
            dense: true,
            title: Text('${t.title}  [${t.state}]'),
            subtitle: Text('角色: ${t.role} · 重试: ${t.retries}/${t.maxRetries}'),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  tooltip: '暂停',
                  icon: const Icon(Icons.pause, size: 18),
                  onPressed: t.state == core.TaskState.running
                      ? () => state.controlTask('pause', t.id, run: false)
                      : null,
                ),
                IconButton(
                  tooltip: '继续',
                  icon: const Icon(Icons.play_arrow, size: 18),
                  onPressed: t.state == core.TaskState.waiting
                      ? () => state.controlTask('resume', t.id)
                      : null,
                ),
                IconButton(
                  tooltip: '取消',
                  icon: const Icon(Icons.cancel, size: 18),
                  onPressed: !t.isTerminal
                      ? () => state.controlTask('cancel', t.id, run: false)
                      : null,
                ),
                IconButton(
                  tooltip: '重试',
                  icon: const Icon(Icons.replay, size: 18),
                  onPressed: t.state == core.TaskState.failed
                      ? () => state.controlTask('retry', t.id)
                      : null,
                ),
                IconButton(
                  tooltip: '重新执行',
                  icon: const Icon(Icons.refresh, size: 18),
                  onPressed: () => state.controlTask('rerun', t.id),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
