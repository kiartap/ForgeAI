import 'package:material_ui/material_ui.dart';
import '../../state/app_state.dart';

/// 终端/日志区：展示执行日志（已脱敏）与构建输出。
class TerminalPanel extends StatelessWidget {
  final AppState state;
  const TerminalPanel({super.key, required this.state});

  @override
  Widget build(BuildContext context) {
    final entries = state.logger.entries;
    if (entries.isEmpty) {
      return const Center(child: Text('等待任务执行…'));
    }
    return ListView.builder(
      itemCount: entries.length,
      itemBuilder: (context, i) {
        final e = entries[i];
        return Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
          child: Text(
            e.toString(),
            style: TextStyle(
              fontFamily: 'monospace',
              fontSize: 12,
              color: e.level.name == 'error' ? Colors.red : null,
            ),
          ),
        );
      },
    );
  }
}
