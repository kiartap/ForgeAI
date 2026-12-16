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
        Row(
          children: <Widget>[
            const Expanded(child: _SecTitle('Agent 列表')),
            _SmallBtn(
              label: '新建子 Agent',
              onTap: () => _showAgentDialog(context, state),
            ),
          ],
        ),
        Row(
          children: <Widget>[
            SizedBox(
              width: 24,
              height: 24,
              child: Checkbox(
                value: state.persistAgentContext,
                materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                onChanged: (bool? v) => state.setPersistAgentContext(v ?? true),
              ),
            ),
            const SizedBox(width: 4),
            const Expanded(
              child: Text(
                '保存完整上下文（重启后恢复；关闭只保存定义与总结）',
                style: TextStyle(fontSize: 10.5, color: AppColors.ink4),
              ),
            ),
          ],
        ),
        const SizedBox(height: 4),
        ...agents.map((core.SubAgent a) {
          final String? assigned = state.master.roleAssignments[a.role];
          final bool builtin = a.id == 'sub-${a.role}';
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
                      if (a.inheritMode != 'none' ||
                          a.contextHistory.isNotEmpty ||
                          a.compressionCount > 0)
                        Padding(
                          padding: const EdgeInsets.only(top: 2),
                          child: Text(
                            '${a.inheritMode == 'full' ? '继承完整上下文' : a.inheritMode == 'summary' ? '仅继承总结' : '独立上下文'}'
                            '${a.inheritFrom != null ? ' ← ${a.inheritFrom}' : ''}'
                            ' · 记忆 ${a.contextHistory.length} 条'
                            ' · 上下文 ${a.contextTokens}/${a.contextWindow} tokens'
                            '（${(a.contextCompressRatio * 100).round()}% 时压缩）'
                            '${a.compressionCount > 0 ? ' · 已压缩 ${a.compressionCount} 次' : ''}',
                            style: const TextStyle(
                                fontSize: 10, color: AppColors.accent),
                          ),
                        ),
                    ],
                  ),
                ),
                if (!builtin)
                  IconButton(
                    tooltip: '编辑子 Agent',
                    padding: EdgeInsets.zero,
                    constraints:
                        const BoxConstraints(minWidth: 28, minHeight: 28),
                    icon: const Icon(Icons.edit_outlined,
                        size: 15, color: AppColors.ink4),
                    onPressed: () =>
                        _showAgentDialog(context, state, existing: a),
                  ),
                if (!builtin)
                  IconButton(
                    tooltip: '删除子 Agent',
                    padding: EdgeInsets.zero,
                    constraints:
                        const BoxConstraints(minWidth: 28, minHeight: 28),
                    icon: const Icon(Icons.close_rounded,
                        size: 16, color: AppColors.ink4),
                    onPressed: () async {
                      final String? err = await state.deleteSubAgent(a.id);
                      if (err != null && context.mounted) {
                        ScaffoldMessenger.maybeOf(context)
                            ?.showSnackBar(SnackBar(content: Text(err)));
                      }
                    },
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
                                .map((core.SubAgent a) =>
                                    DropdownMenuItem<String>(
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
        const SizedBox(height: 14),
        Row(
          children: <Widget>[
            const Expanded(child: _SecTitle('提示词钩子（调试）')),
            TextButton(
              onPressed: state.clearHookTraces,
              style: TextButton.styleFrom(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                minimumSize: Size.zero,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              child: const Text('清空记录',
                  style: TextStyle(fontSize: 10.5, color: AppColors.ink3)),
            ),
          ],
        ),
        _HooksDebugCard(state: state),
      ],
    );
  }
}

class _HooksDebugCard extends StatelessWidget {
  final AppState state;
  const _HooksDebugCard({required this.state});

  @override
  Widget build(BuildContext context) {
    final List<Map<String, dynamic>> hooks = state.promptHooks.toJsonList();
    final List<Map<String, dynamic>> traces =
        state.promptHooks.tracesToJson(limit: 6);
    return Container(
      padding: const EdgeInsets.all(11),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(11),
        border: Border.all(color: AppColors.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          if (hooks.isEmpty)
            const Text(
              '暂无插件提示词钩子。插件声明 prompt 权限并注册钩子后，会在此显示阶段、优先级与最近改写记录。',
              style: TextStyle(fontSize: 10.5, color: AppColors.ink4),
            )
          else
            ...hooks.map((Map<String, dynamic> h) => Padding(
                  padding: const EdgeInsets.only(bottom: 4),
                  child: Text(
                    '${h['plugin_id']} / ${h['name']} · 阶段 ${h['stage']} · 优先级 ${h['priority']}',
                    style:
                        const TextStyle(fontSize: 10.5, color: AppColors.ink2),
                  ),
                )),
          const SizedBox(height: 8),
          const Text(
            '最近改写记录',
            style: TextStyle(
                fontSize: 10,
                fontWeight: FontWeight.w600,
                color: AppColors.ink4),
          ),
          const SizedBox(height: 3),
          if (traces.isEmpty)
            const Text('暂无执行记录（运行任务或插件预览后显示）',
                style: TextStyle(fontSize: 10, color: AppColors.ink4))
          else
            ...traces.map((Map<String, dynamic> t) {
              final String err = (t['error'] ?? '').toString();
              final String preview = (t['preview'] ?? '').toString();
              return Padding(
                padding: const EdgeInsets.only(bottom: 5),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      '${t['stage']} · ${t['plugin_id']}/${t['hook']} · ${t['action']}'
                      '${t['changed'] == true ? ' · 已改写' : ''}'
                      '${t['before_len'] != null ? ' (${t['before_len']}→${t['after_len']})' : ''}'
                      '${err.isNotEmpty ? ' · 错误: $err' : ''}',
                      style: TextStyle(
                        fontSize: 10,
                        color:
                            err.isNotEmpty ? Colors.redAccent : AppColors.ink3,
                      ),
                    ),
                    if (preview.isNotEmpty && t['changed'] == true)
                      Text(
                        preview,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                            fontSize: 9.5, color: AppColors.ink4),
                      ),
                  ],
                ),
              );
            }),
        ],
      ),
    );
  }
}

Future<void> _showAgentDialog(BuildContext context, AppState state,
    {core.SubAgent? existing}) async {
  final bool editing = existing != null;
  final TextEditingController idCtrl =
      TextEditingController(text: existing?.id ?? '');
  final TextEditingController descCtrl =
      TextEditingController(text: existing?.description ?? '');
  final TextEditingController promptCtrl =
      TextEditingController(text: existing?.customPrompt ?? '');
  String role = existing?.role ?? 'code';
  String inheritMode = existing?.inheritMode ?? 'none';
  String? inheritFrom = existing?.inheritFrom;
  String? error;
  final List<core.SubAgent> parents = state.subAgents;
  if (editing &&
      inheritFrom != null &&
      !parents.any((core.SubAgent a) => a.id == inheritFrom)) {
    inheritFrom = null;
    inheritMode = 'none';
  }
  const List<String> roles = <String>[
    'code',
    'review',
    'search',
    'terminal',
    'build',
    'test',
  ];
  bool busy = false;
  await showDialog<void>(
    context: context,
    builder: (BuildContext ctx) => StatefulBuilder(
      builder: (BuildContext ctx, StateSetter setSt) => AlertDialog(
        title: Text(editing ? '编辑子 Agent' : '新建子 Agent',
            style: const TextStyle(fontSize: 16)),
        content: SizedBox(
          width: 440,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                const Text('ID（如 sub-api / sub-ui）',
                    style: TextStyle(fontSize: 11.5, color: AppColors.ink3)),
                const SizedBox(height: 4),
                TextField(
                  controller: idCtrl,
                  enabled: !editing,
                  decoration: const InputDecoration(
                    hintText: '字母、数字、_、-',
                    isDense: true,
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 10),
                const Text('角色',
                    style: TextStyle(fontSize: 11.5, color: AppColors.ink3)),
                const SizedBox(height: 4),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: AppColors.lineStrong),
                  ),
                  child: DropdownButtonHideUnderline(
                    child: DropdownButton<String>(
                      value: role,
                      isExpanded: true,
                      style:
                          const TextStyle(fontSize: 12.5, color: AppColors.ink),
                      items: roles
                          .map((String r) => DropdownMenuItem<String>(
                              value: r, child: Text(r)))
                          .toList(growable: false),
                      onChanged: editing
                          ? null
                          : (String? v) => setSt(() => role = v ?? 'code'),
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                const Text('职责/专长描述（会写入系统提示词）',
                    style: TextStyle(fontSize: 11.5, color: AppColors.ink3)),
                const SizedBox(height: 4),
                TextField(
                  controller: descCtrl,
                  decoration: const InputDecoration(
                    hintText: '例如：专门负责 REST API 与数据模型层改造',
                    isDense: true,
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 10),
                const Text('额外提示词（可选，创建者指定的专属指令）',
                    style: TextStyle(fontSize: 11.5, color: AppColors.ink3)),
                const SizedBox(height: 4),
                TextField(
                  controller: promptCtrl,
                  maxLines: 2,
                  decoration: const InputDecoration(
                    hintText: '例如：修改前先阅读 docs/API.md；禁止改动数据库迁移文件',
                    isDense: true,
                    border: OutlineInputBorder(),
                  ),
                ),
                if (!editing) ...<Widget>[
                  const SizedBox(height: 12),
                  const Text('继承旧子 Agent 的上下文/总结',
                      style: TextStyle(fontSize: 11.5, color: AppColors.ink3)),
                  const SizedBox(height: 4),
                  Row(
                    children: <Widget>[
                      Expanded(
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 10),
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(color: AppColors.lineStrong),
                          ),
                          child: DropdownButtonHideUnderline(
                            child: DropdownButton<String?>(
                              value: inheritFrom,
                              isExpanded: true,
                              hint: const Text('选择旧子 Agent',
                                  style: TextStyle(
                                      fontSize: 12, color: AppColors.ink4)),
                              style: const TextStyle(
                                  fontSize: 12, color: AppColors.ink),
                              items: parents
                                  .map((core.SubAgent a) =>
                                      DropdownMenuItem<String?>(
                                        value: a.id,
                                        child: Text('${a.id} · ${a.role}'),
                                      ))
                                  .toList(growable: false),
                              onChanged: (String? v) => setSt(() {
                                inheritFrom = v;
                                if (v == null) inheritMode = 'none';
                                if (v != null && inheritMode == 'none') {
                                  inheritMode = 'summary';
                                }
                              }),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 10),
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(color: AppColors.lineStrong),
                          ),
                          child: DropdownButtonHideUnderline(
                            child: DropdownButton<String>(
                              value: inheritMode,
                              isExpanded: true,
                              style: const TextStyle(
                                  fontSize: 12, color: AppColors.ink),
                              items: const <DropdownMenuItem<String>>[
                                DropdownMenuItem(
                                    value: 'none', child: Text('不继承')),
                                DropdownMenuItem(
                                    value: 'summary', child: Text('仅继承总结')),
                                DropdownMenuItem(
                                    value: 'full', child: Text('继承完整上下文')),
                              ],
                              onChanged: (String? v) => setSt(() {
                                inheritMode = v ?? 'none';
                                if (inheritMode != 'none' &&
                                    inheritFrom == null &&
                                    parents.isNotEmpty) {
                                  inheritFrom = parents.first.id;
                                }
                                if (inheritMode == 'none') inheritFrom = null;
                              }),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  const Text(
                    '完整上下文：复制旧子 Agent 的全部对话/工具记忆；仅继承总结：只带旧子 Agent 的压缩总结，上下文更省。',
                    style: TextStyle(fontSize: 10.5, color: AppColors.ink4),
                  ),
                ],
                if (error != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text(error!,
                        style: const TextStyle(
                            fontSize: 11.5, color: Colors.redAccent)),
                  ),
              ],
            ),
          ),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: busy ? null : () => Navigator.of(ctx).pop(),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: busy
                ? null
                : () async {
                    setSt(() {
                      busy = true;
                      error = null;
                    });
                    final String? err = editing
                        ? await state.updateSubAgent(
                            id: existing.id,
                            description: descCtrl.text,
                            customPrompt: promptCtrl.text,
                          )
                        : await state.createSubAgent(
                            id: idCtrl.text,
                            role: role,
                            description: descCtrl.text,
                            inheritMode: inheritMode,
                            inheritFrom: inheritFrom,
                            customPrompt: promptCtrl.text,
                          );
                    if (!ctx.mounted) return;
                    if (err == null) {
                      Navigator.of(ctx).pop();
                    } else {
                      setSt(() {
                        busy = false;
                        error = err;
                      });
                    }
                  },
            child: Text(busy ? '保存中…' : (editing ? '保存' : '创建')),
          ),
        ],
      ),
    ),
  );
  idCtrl.dispose();
  descCtrl.dispose();
  promptCtrl.dispose();
}

class _SmallBtn extends StatelessWidget {
  final String label;
  final VoidCallback onTap;
  const _SmallBtn({required this.label, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return InkWell(
      borderRadius: BorderRadius.circular(7),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
        decoration: BoxDecoration(
          color: AppColors.accent,
          borderRadius: BorderRadius.circular(7),
        ),
        child: Text(label,
            style: const TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
                color: Colors.white)),
      ),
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
