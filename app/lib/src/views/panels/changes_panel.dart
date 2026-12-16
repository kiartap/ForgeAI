import 'package:material_ui/material_ui.dart';
import '../../state/app_state.dart';
import '../../theme.dart';

/// 改动面板：列出本次会话中 Agent 写入/修改过的文件。
class ChangesPanel extends StatelessWidget {
  final AppState state;
  final ValueChanged<String> onOpenFile;
  const ChangesPanel(
      {super.key, required this.state, required this.onOpenFile});

  @override
  Widget build(BuildContext context) {
    final List<Map<String, dynamic>> changes = state.changeLog;
    if (changes.isEmpty) {
      return const Center(
        child: Padding(
          padding: EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Icon(Icons.alt_route_rounded, size: 30, color: AppColors.ink4),
              SizedBox(height: 10),
              Text('尚无改动',
                  style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: AppColors.ink3)),
              SizedBox(height: 4),
              Text('Agent 写入的文件会出现在这里',
                  style: TextStyle(fontSize: 11.5, color: AppColors.ink4)),
            ],
          ),
        ),
      );
    }
    return ListView(
      padding: const EdgeInsets.all(14),
      children: changes.map((Map<String, dynamic> c) {
        return Material(
          color: Colors.white,
          borderRadius: BorderRadius.circular(10),
          child: InkWell(
            borderRadius: BorderRadius.circular(10),
            hoverColor: AppColors.bgSubtle,
            onTap: () => onOpenFile('${c['path']}'),
            child: Container(
              margin: const EdgeInsets.only(bottom: 6),
              padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 9),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: AppColors.line),
              ),
              child: Row(
                children: <Widget>[
                  const Icon(Icons.description_outlined,
                      size: 15, color: AppColors.ink3),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      '${c['path']}',
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontFamily: 'monospace',
                        fontSize: 12,
                        color: AppColors.ink2,
                      ),
                    ),
                  ),
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                    decoration: BoxDecoration(
                      color: AppColors.okSoft,
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Text(
                      '+${c['diff'] ?? 0} 行',
                      style: const TextStyle(
                        fontSize: 10.5,
                        fontWeight: FontWeight.w600,
                        color: AppColors.ok,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      }).toList(growable: false),
    );
  }
}
