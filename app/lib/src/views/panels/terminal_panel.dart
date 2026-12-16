import 'package:material_ui/material_ui.dart';
import 'package:forgeai_core/forgeai_core.dart' as core;
import '../../state/app_state.dart';
import '../../theme.dart';

/// 日志面板：展示结构化执行日志（已脱敏，不包含任何凭证）。
class TerminalPanel extends StatelessWidget {
  final AppState state;
  const TerminalPanel({super.key, required this.state});

  @override
  Widget build(BuildContext context) {
    final List<core.LogEntry> entries = state.logger.entries;
    final List<core.LogEntry> recent =
        entries.length > 100 ? entries.sublist(entries.length - 100) : entries;

    return Container(
      decoration: const BoxDecoration(
        color: AppColors.sidebar,
        border: Border(top: BorderSide(color: AppColors.line)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 8, 12, 4),
            child: Row(
              children: <Widget>[
                const Icon(Icons.terminal_rounded,
                    size: 13, color: AppColors.ink3),
                const SizedBox(width: 6),
                const Text(
                  '运行日志',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    color: AppColors.ink4,
                    letterSpacing: 0.4,
                  ),
                ),
                const Spacer(),
                Text(
                  '${entries.length} 条',
                  style: const TextStyle(fontSize: 10.5, color: AppColors.ink4),
                ),
              ],
            ),
          ),
          Expanded(
            child: entries.isEmpty
                ? const Center(
                    child: Text(
                      '暂无日志',
                      style: TextStyle(fontSize: 11.5, color: AppColors.ink4),
                    ),
                  )
                : ListView.builder(
                    padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
                    itemCount: recent.length,
                    itemBuilder: (BuildContext context, int i) {
                      final core.LogEntry e = recent[i];
                      final Color color = e.level == core.LogLevel.error
                          ? AppColors.err
                          : e.level == core.LogLevel.warn
                              ? AppColors.warn
                              : AppColors.ink3;
                      final String t =
                          '${e.time.hour.toString().padLeft(2, '0')}:'
                          '${e.time.minute.toString().padLeft(2, '0')}:'
                          '${e.time.second.toString().padLeft(2, '0')}';
                      return Padding(
                        padding: const EdgeInsets.symmetric(vertical: 1.5),
                        child: Text(
                          '$t ${e.scope}: ${e.message}',
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontFamily: 'monospace',
                            fontSize: 10.5,
                            height: 1.45,
                            color: color,
                          ),
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}
