import 'package:material_ui/material_ui.dart';
import 'package:forgeai_core/forgeai_core.dart' as core;
import '../../state/app_state.dart';
import '../../theme.dart';

/// Agent 面板：列出全部子 Agent，并支持按角色覆盖分配。
class AgentsPanel extends StatelessWidget {
  final AppState state;
  const AgentsPanel({super.key, required this.state});

  static const List<String> _roles = <String>[
    'code',
    'review',
    'search',
    'terminal',
    'build',
    'test',
  ];

  @override
  Widget build(BuildContext context) {
    final List<core.SubAgent> agents = state.subAgents;
    return ListView(
      padding: const EdgeInsets.all(14),
      children: <Widget>[
        const _SecTitle('Agent 列表'),
        ...agents.map((core.SubAgent a) {
          final String? assigned = state.master.roleAssignments[a.role];
          return Container(
            margin: const EdgeInsets.only(bottom: 7),
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: AppColors.line),
            ),
            child: Row(
              children: <Widget>[
                Container(
                  width: 28,
                  height: 28,
                  decoration: BoxDecoration(
                    color: AppColors.accentSoft,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: const Icon(Icons.smart_toy_outlined,
                      size: 15, color: AppColors.accent),
                ),
                const SizedBox(width: 9),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Row(
                        children: <Widget>[
                          Text(
                            a.id,
                            style: const TextStyle(
                                fontSize: 12.5, fontWeight: FontWeight.w600),
                          ),
                          const SizedBox(width: 6),
                          Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 6, vertical: 1.5),
                            decoration: BoxDecoration(
                              color: AppColors.accentSoft,
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: Text(
                              a.role,
                              style: const TextStyle(
                                fontSize: 10,
                                fontWeight: FontWeight.w600,
                                color: AppColors.accent,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '${a.description} · 模型 ${a.modelConfigId ?? '未绑定'}'
                        '${assigned != null ? ' · 指定用于 $a.role' : ''}',
                        style: const TextStyle(
                            fontSize: 10.5, color: AppColors.ink4),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          );
        }),
        const SizedBox(height: 14),
        const _SecTitle('角色分配覆盖'),
        Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(11),
            border: Border.all(color: AppColors.line),
          ),
          child: Column(
            children: _roles.map((String role) {
              final String? current = state.master.roleAssignments[role];
              return Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Row(
                  children: <Widget>[
                    SizedBox(
                      width: 78,
                      child: Text(
                        role,
                        style: const TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w500,
                          color: AppColors.ink2,
                        ),
                      ),
                    ),
                    Expanded(
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 10),
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(color: AppColors.lineStrong),
                        ),
                        child: DropdownButtonHideUnderline(
                          child: DropdownButton<String>(
                            value: current,
                            isExpanded: true,
                            hint: Text(
                              '自动（按角色匹配 sub-$role）',
                              style: const TextStyle(
                                  fontSize: 12, color: AppColors.ink4),
                            ),
                            style: const TextStyle(
                                fontSize: 12, color: AppColors.ink),
                            icon: const Icon(Icons.expand_more_rounded,
                                size: 17, color: AppColors.ink3),
                            items: agents
                                .map((core.SubAgent a) => DropdownMenuItem<String>(
                                      value: a.id,
                                      child: Text(a.id,
                                          style: const TextStyle(fontSize: 12)),
                                    ))
                                .toList(growable: false),
                            onChanged: (String? v) {
                              if (v != null) state.assignAgent(role, v);
                            },
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              );
            }).toList(growable: false),
          ),
        ),
      ],
    );
  }
}

class _SecTitle extends StatelessWidget {
  final String text;
  const _SecTitle(this.text);

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Text(
        text,
        style: const TextStyle(
          fontSize: 11.5,
          fontWeight: FontWeight.w700,
          color: AppColors.ink4,
          letterSpacing: 0.4,
        ),
      ),
    );
  }
}