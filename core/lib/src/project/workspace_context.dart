import 'dart:convert';
import 'dart:io';

import 'repo_map.dart';
import 'skill_registry.dart';

/// 项目上下文：把"这个项目的规矩"和"这个项目的结构"喂给 Agent。
///
/// - 规约：读取项目根的 `AGENTS.md` / `ForgeAI.md`（AGENTS.md 已是跨工具
///   开放标准，25+ 工具原生支持），作为系统提示词的一部分强制遵守。
/// - 结构：按任务文本现场生成仓库地图（见 [RepoMapBuilder]）。
///
/// 宿主只需在派发任务前调用 [forTask]，把返回文本拼进系统提示词。
class WorkspaceContext {
  WorkspaceContext({required String root, RepoMapBuilder? repoMap, SkillRegistry? skills})
      : root = RepoMapBuilder.normalizeRoot(root),
        repoMap = repoMap ?? RepoMapBuilder(root: root),
        skills = skills ?? SkillRegistry(root: root);

  final String root;
  final RepoMapBuilder repoMap;

  /// 项目技能库（`.forgeai/skills/*/SKILL.md`）。
  final SkillRegistry skills;

  /// 依次尝试的规约文件名（AGENTS.md 优先）。
  static const List<String> instructionNames = <String>[
    'AGENTS.md',
    'ForgeAI.md',
    'FORGEAI.md',
  ];

  static const int maxInstructionChars = 16000;

  String? _instructionCache;
  String _instructionStamp = '';

  /// 项目规约正文（无则空字符串）。文件变化时自动重读。
  String get instructions {
    final List<String> stamps = <String>[];
    for (final String name in instructionNames) {
      final File f = File('$root/$name');
      try {
        if (!f.existsSync()) continue;
        final FileStat stat = f.statSync();
        stamps
            .add('$name:${stat.modified.millisecondsSinceEpoch}:${stat.size}');
      } catch (_) {
        continue;
      }
    }
    final String stamp = stamps.join('|');
    if (_instructionCache != null && stamp == _instructionStamp) {
      return _instructionCache!;
    }
    final List<String> sources = <String>[];
    for (final String name in instructionNames) {
      final File f = File('$root/$name');
      try {
        if (!f.existsSync()) continue;
        String body = utf8.decode(f.readAsBytesSync(), allowMalformed: true);
        if (body.length > maxInstructionChars) {
          body = '${body.substring(0, maxInstructionChars)}\n…（已截断）';
        }
        body = body.trim();
        if (body.isEmpty) continue;
        sources.add('[来源：$name]\n$body');
      } catch (_) {
        continue;
      }
    }
    _instructionStamp = stamp;
    _instructionCache = sources.join('\n\n');
    return _instructionCache!;
  }

  /// 拼给子 Agent / 主控的系统提示词补充块。
  ///
  /// [maxMapChars] 控制仓库地图的体积，默认约 1200 token。
  String forTask(
    String taskText, {
    int maxMapChars = 4200,
    bool includeInstructions = true,
    int maxSkillChars = 6000,
  }) {
    final bool hasInstructions = includeInstructions && instructions.isNotEmpty;
    final String map = repoMap.build(taskText, maxChars: maxMapChars);
    final String skillText = skills.promptSection(maxChars: maxSkillChars);
    if (!hasInstructions && map.isEmpty && skillText.isEmpty) return '';
    final StringBuffer sb = StringBuffer();
    if (hasInstructions) {
      sb
        ..writeln('项目规约（仓库内的 AGENTS.md 类文件，属于硬性要求，必须遵守）：')
        ..writeln(instructions)
        ..writeln();
    }
    if (skillText.isNotEmpty) {
      sb
        ..writeln(skillText)
        ..writeln();
    }
    if (map.isNotEmpty) {
      sb
        ..writeln(map)
        ..writeln()
        ..writeln('使用方式：先用上面的结构确认要改的文件与目录；'
            '新建文件前用 fs.list 确认父目录存在；'
            '不要凭印象编造文件名或路径。');
    }
    return sb.toString().trimRight();
  }

  /// 给主控做计划用的轻量上下文：规约 + 文件清单 + 关键入口。
  String forPlan(String requirement, {int maxChars = 2600}) {
    final StringBuffer sb = StringBuffer();
    if (instructions.isNotEmpty) {
      final String brief = instructions.length > 1200
          ? '${instructions.substring(0, 1200)}\n…（已截断）'
          : instructions;
      sb
        ..writeln('项目规约（摘要，任务拆分要遵守）：')
        ..writeln(brief)
        ..writeln();
    }
    final String map = repoMap.build(requirement, maxChars: maxChars);
    if (map.isNotEmpty) sb.writeln(map);
    // 主控拆任务时只需要知道有哪些技能，正文留给执行者。
    final List<Skill> enabled = skills.scan().where((Skill s) => s.enabled).toList();
    if (enabled.isNotEmpty) {
      sb
        ..writeln()
        ..writeln('可用技能（任务命中时在子任务里点名让执行者遵守）：')
        ..writeln(enabled
            .map((Skill s) =>
                '- ${s.name}：${s.description.isEmpty ? '（无描述）' : s.description}')
            .join('\n'));
    }
    return sb.toString().trimRight();
  }
}
