import 'package:material_ui/material_ui.dart';
import 'package:forgeai_core/forgeai_core.dart';
import '../../state/app_state.dart';
import '../../theme.dart';

/// 底部状态栏：运行状态、任务统计、插件/工具数量。
class StatusBar extends StatelessWidget {
  final AppState state;
  const StatusBar({super.key, required this.state});

  @override
  Widget build(BuildContext context) {
    final List<Task> tasks = state.tasks;
    final int running =
        tasks.where((Task t) => t.state == TaskState.running).length;
    final int done = tasks.where((Task t) => t.state == TaskState.done).length;
    final int failed =
        tasks.where((Task t) => t.state == TaskState.failed).length;
    final bool busy = state.busy || running > 0;
    final Color dotColor = busy
        ? AppColors.accent
        : failed > 0
            ? AppColors.err
            : tasks.isNotEmpty
                ? AppColors.ok
                : AppColors.ink4;

    return Container(
      height: 30,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      decoration: const BoxDecoration(
        color: AppColors.sidebar,
        border: Border(top: BorderSide(color: AppColors.line)),
      ),
      child: Row(
        children: <Widget>[
          Container(
            width: 7,
            height: 7,
            decoration: BoxDecoration(shape: BoxShape.circle, color: dotColor),
          ),
          const SizedBox(width: 6),
          Text(
            busy ? '执行中' : (state.isRemote ? '远程 · 空闲' : '空闲'),
            style: const TextStyle(fontSize: 11, color: AppColors.ink3),
          ),
          const SizedBox(width: 14),
          Text(
            '任务 ${tasks.length}',
            style: const TextStyle(fontSize: 11, color: AppColors.ink3),
          ),
          if (tasks.isNotEmpty) ...<Widget>[
            const SizedBox(width: 12),
            Text(
              '运行 $running · 完成 $done · 失败 $failed',
              style: const TextStyle(fontSize: 11, color: AppColors.ink3),
            ),
          ],
          const Spacer(),
          if (!state.lastUsage.isEmpty) ...<Widget>[
            Text(
              '用量 ${state.lastUsage.label}',
              style: const TextStyle(
                  fontSize: 11, color: AppColors.ink3, fontFeatures: <FontFeature>[
                FontFeature.tabularFigures()
              ]),
            ),
            const SizedBox(width: 12),
          ],
          Text(
            '工具 ${state.toolCount} · 插件 ${state.pluginCount}',
            style: const TextStyle(fontSize: 11, color: AppColors.ink4),
          ),
          const SizedBox(width: 12),
          Text(
            state.isRemote ? '远端 ${state.remoteHost}' : '数据目录 ~/ForgeAI/data',
            style: const TextStyle(fontSize: 10.5, color: AppColors.ink4),
          ),
        ],
      ),
    );
  }
}
