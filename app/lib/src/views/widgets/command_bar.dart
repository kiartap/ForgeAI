import 'package:material_ui/material_ui.dart';
import '../../state/app_state.dart';

/// 顶部命令栏：项目/无头服务状态与快捷操作。
class CommandBar extends StatelessWidget {
  final AppState state;
  final VoidCallback onOpenSettings;
  const CommandBar({
    super.key,
    required this.state,
    required this.onOpenSettings,
  });

  @override
  Widget build(BuildContext context) {
    final project = state.projects.active;
    return Container(
      height: 44,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      color: const Color(0xFF1E1E1E),
      child: Row(
        children: [
          const Icon(Icons.code, color: Colors.blue, size: 20),
          const SizedBox(width: 8),
          const Text('ForgeAI',
              style: TextStyle(fontWeight: FontWeight.bold, fontSize: 15)),
          const SizedBox(width: 16),
          Text('项目: ${project?.name ?? "未打开"}'),
          const Spacer(),
          if (state.headlessRunning)
            Chip(
              avatar: const Icon(Icons.web, size: 14),
              label: Text(state.headlessConfig.accessUrl),
            ),
          IconButton(
            tooltip: '设置（模型 / Agent / 无头服务）',
            icon: const Icon(Icons.settings),
            onPressed: onOpenSettings,
          ),
        ],
      ),
    );
  }
}
