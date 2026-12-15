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
                      ? () { t.pause(); state.logger.info('ui', 'paused ${t.id}'); }
                      : null,
                ),
                IconButton(
                  tooltip: '继续',
                  icon: const Icon(Icons.play_arrow, size: 18),
                  onPressed: t.state == core.TaskState.waiting
                      ? () { t.resume(); state.logger.info('ui', 'resumed ${t.id}'); }
                      : null,
                ),
                IconButton(
                  tooltip: '取消',
                  icon: const Icon(Icons.cancel, size: 18),
                  onPressed: !t.isTerminal ? () => t.cancel() : null,
                ),
                IconButton(
                  tooltip: '重新执行',
                  icon: const Icon(Icons.replay, size: 18),
                  onPressed: () { t.reset(); state.logger.info('ui', 'reset ${t.id}'); },
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
