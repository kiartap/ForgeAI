import 'package:material_ui/material_ui.dart';
import '../../state/app_state.dart';
import '../../theme.dart';

/// 计划面板：展示主控 Agent 拆解出的任务步骤与依赖。
class PlanPanel extends StatelessWidget {
  final AppState state;
  const PlanPanel({super.key, required this.state});

  @override
  Widget build(BuildContext context) {
    final Map<String, dynamic>? plan = state.lastPlan;
    final List<dynamic> tasks =
        (plan?['tasks'] as List<dynamic>?) ?? <dynamic>[];
    if (tasks.isEmpty) {
      return const _EmptyHint(
        icon: Icons.format_list_bulleted_rounded,
        title: '尚无计划',
        desc: '提交需求后，主控 Agent 会在此展示拆解出的任务',
      );
    }
    return ListView(
      padding: const EdgeInsets.all(14),
      children: <Widget>[
        Text(
          '共 ${tasks.length} 个任务',
          style: const TextStyle(
            fontSize: 11.5,
            fontWeight: FontWeight.w700,
            color: AppColors.ink4,
            letterSpacing: 0.4,
          ),
        ),
        const SizedBox(height: 10),
        ...tasks.asMap().entries.map((MapEntry<int, dynamic> e) {
          final Map<String, dynamic> t =
              Map<String, dynamic>.from(e.value as Map);
          final List<dynamic> deps =
              (t['depends_on'] as List<dynamic>?) ?? <dynamic>[];
          return Container(
            margin: const EdgeInsets.only(bottom: 8),
            padding: const EdgeInsets.all(11),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(11),
              border: Border.all(color: AppColors.line),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Container(
                  width: 21,
                  height: 21,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: AppColors.accentSoft,
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(
                    '${e.key + 1}',
                    style: const TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      color: AppColors.accent,
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Row(
                        children: <Widget>[
                          Flexible(
                            child: Text(
                              '${t['title'] ?? ''}',
                              style: const TextStyle(
                                  fontSize: 12.5, fontWeight: FontWeight.w600),
                            ),
                          ),
                          const SizedBox(width: 6),
                          Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 7, vertical: 1.5),
                            decoration: BoxDecoration(
                              color: AppColors.accentSoft,
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: Text(
                              '${t['role'] ?? ''}',
                              style: const TextStyle(
                                fontSize: 10.5,
                                fontWeight: FontWeight.w600,
                                color: AppColors.accent,
                              ),
                            ),
                          ),
                        ],
                      ),
                      if ((t['description'] ?? '').toString().isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(top: 3),
                          child: Text(
                            '${t['description']}',
                            style: const TextStyle(
                                fontSize: 11.5, color: AppColors.ink3),
                          ),
                        ),
                      if (deps.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(top: 3),
                          child: Text(
                            '依赖 #${deps.map((dynamic d) => (d as num) + 1).join(', #')}',
                            style: const TextStyle(
                                fontSize: 10.5, color: AppColors.ink4),
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          );
        }),
      ],
    );
  }
}

class _EmptyHint extends StatelessWidget {
  final IconData icon;
  final String title;
  final String desc;
  const _EmptyHint(
      {required this.icon, required this.title, required this.desc});

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(icon, size: 30, color: AppColors.ink4),
            const SizedBox(height: 10),
            Text(title,
                style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: AppColors.ink3)),
            const SizedBox(height: 4),
            Text(
              desc,
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 11.5, color: AppColors.ink4),
            ),
          ],
        ),
      ),
    );
  }
}
