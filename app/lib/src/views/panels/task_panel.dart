import 'package:material_ui/material_ui.dart';
import 'package:forgeai_core/forgeai_core.dart' as core;
import '../../state/app_state.dart';
import '../../theme.dart';

/// 后台任务面板：状态胶囊 + 暂停/继续/取消/重试/重新执行。
class TaskPanel extends StatelessWidget {
  final AppState state;
  const TaskPanel({super.key, required this.state});

  @override
  Widget build(BuildContext context) {
    final List<core.Task> tasks = state.tasks;
    if (tasks.isEmpty) {
      return const Center(
        child: Text(
          '尚无任务 · 提交需求后显示执行计划',
          style: TextStyle(fontSize: 12, color: AppColors.ink4),
        ),
      );
    }
    return ListView.builder(
      padding: const EdgeInsets.fromLTRB(14, 0, 14, 6),
      itemCount: tasks.length,
      itemBuilder: (BuildContext context, int i) {
        final core.Task t = tasks[i];
        return Container(
          margin: const EdgeInsets.only(bottom: 6),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: AppColors.line),
          ),
          child: Row(
            children: <Widget>[
              _StatePill(status: t.state),
              const SizedBox(width: 9),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      t.title,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          fontSize: 12.5, fontWeight: FontWeight.w500),
                    ),
                    Text(
                      '角色 ${t.role} · 重试 ${t.retries}/${t.maxRetries}'
                      '${t.error != null ? ' · ${t.error}' : ''}',
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          fontSize: 10.5, color: AppColors.ink4),
                    ),
                  ],
                ),
              ),
              if (!state.isRemote) ...<Widget>[
                _ActionIcon(
                  icon: Icons.pause_rounded,
                  tooltip: '暂停',
                  enabled: t.state == core.TaskState.running,
                  onTap: () => state.controlTask('pause', t.id, run: false),
                ),
                _ActionIcon(
                  icon: Icons.play_arrow_rounded,
                  tooltip: '继续',
                  enabled: t.state == core.TaskState.waiting,
                  onTap: () => state.controlTask('resume', t.id),
                ),
                _ActionIcon(
                  icon: Icons.stop_circle_outlined,
                  tooltip: '取消',
                  enabled: !t.isTerminal,
                  onTap: () => state.controlTask('cancel', t.id, run: false),
                ),
                _ActionIcon(
                  icon: Icons.replay_rounded,
                  tooltip: '重试',
                  enabled: t.state == core.TaskState.failed,
                  onTap: () => state.controlTask('retry', t.id),
                ),
                _ActionIcon(
                  icon: Icons.refresh_rounded,
                  tooltip: '重新执行',
                  enabled: true,
                  onTap: () => state.controlTask('rerun', t.id),
                ),
              ],
            ],
          ),
        );
      },
    );
  }
}

class _StatePill extends StatelessWidget {
  final String status;
  const _StatePill({required this.status});

  @override
  Widget build(BuildContext context) {
    Color bg = AppColors.bgMuted;
    Color fg = AppColors.ink3;
    if (status == core.TaskState.done) {
      bg = AppColors.okSoft;
      fg = AppColors.ok;
    } else if (status == core.TaskState.failed) {
      bg = AppColors.errSoft;
      fg = AppColors.err;
    } else if (status == core.TaskState.running) {
      bg = AppColors.accentSoft;
      fg = AppColors.accent;
    } else if (status == core.TaskState.waiting) {
      bg = AppColors.warnSoft;
      fg = AppColors.warn;
    } else if (status == core.TaskState.cancelled) {
      bg = AppColors.purpleSoft;
      fg = AppColors.purple;
    }
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        status,
        style:
            TextStyle(fontSize: 10.5, fontWeight: FontWeight.w600, color: fg),
      ),
    );
  }
}

class _ActionIcon extends StatelessWidget {
  final IconData icon;
  final String tooltip;
  final bool enabled;
  final VoidCallback onTap;

  const _ActionIcon({
    required this.icon,
    required this.tooltip,
    required this.enabled,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: InkWell(
        borderRadius: BorderRadius.circular(6),
        onTap: enabled ? onTap : null,
        child: Padding(
          padding: const EdgeInsets.all(4),
          child: Icon(
            icon,
            size: 16,
            color: enabled
                ? AppColors.ink3
                : AppColors.ink4.withValues(alpha: 0.4),
          ),
        ),
      ),
    );
  }
}
