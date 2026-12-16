import 'package:material_ui/material_ui.dart';
import 'package:forgeai_core/forgeai_core.dart';
import '../../state/app_state.dart';
import '../../theme.dart';

/// 顶部栏：项目面包屑 + 运行中的任务提示 + 取消 + 刷新。
class TopBar extends StatelessWidget {
  final AppState state;
  final VoidCallback onRefresh;

  const TopBar({super.key, required this.state, required this.onRefresh});

  @override
  Widget build(BuildContext context) {
    final Project? project = state.projects.active;
    final int running =
        state.tasks.where((Task t) => t.state == TaskState.running).length;
    final int done =
        state.tasks.where((Task t) => t.state == TaskState.done).length;
    final int total = state.tasks.length;

    return Container(
      height: 52,
      padding: const EdgeInsets.symmetric(horizontal: 16),
      decoration: const BoxDecoration(
        color: Color(0xF2FFFFFF),
        border: Border(bottom: BorderSide(color: AppColors.line)),
      ),
      child: Row(
        children: <Widget>[
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            constraints: const BoxConstraints(maxWidth: 320),
            decoration: BoxDecoration(
              color: AppColors.bgSubtle,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: AppColors.line),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Icon(
                    state.isRemote
                        ? Icons.cloud_outlined
                        : Icons.folder_outlined,
                    size: 14,
                    color: state.isRemote ? AppColors.ok : AppColors.ink4),
                const SizedBox(width: 7),
                Flexible(
                  child: Text(
                    state.isRemote
                        ? '远程 · ${state.remoteHost}'
                        : (project?.name ?? '未打开项目'),
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                        fontSize: 12, color: AppColors.ink2),
                  ),
                ),
              ],
            ),
          ),
          const Spacer(),
          if (state.busy)
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  const SizedBox(
                    width: 12,
                    height: 12,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: AppColors.accent,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    'Agent 执行中 $done/$total',
                    style: const TextStyle(
                        fontSize: 12, color: AppColors.ink3),
                  ),
                  const SizedBox(width: 8),
                  OutlinedButton(
                    onPressed: state.cancelAll,
                    style: OutlinedButton.styleFrom(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 10, vertical: 5),
                      minimumSize: Size.zero,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    child: const Text('取消', style: TextStyle(fontSize: 11.5)),
                  ),
                ],
              ),
            )
          else if (running == 0 && total > 0)
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: Text(
                '${state.tasks.where((Task t) => t.state == TaskState.failed).length == 0 ? '全部完成' : '部分失败'}',
                style: const TextStyle(fontSize: 12, color: AppColors.ink3),
              ),
            ),
          IconButton(
            onPressed: onRefresh,
            tooltip: '刷新',
            icon: const Icon(Icons.refresh_rounded,
                size: 18, color: AppColors.ink3),
            splashRadius: 16,
            constraints: const BoxConstraints.tightFor(width: 32, height: 32),
            padding: EdgeInsets.zero,
          ),
        ],
      ),
    );
  }
}