import 'dart:convert';
import 'dart:io';

/// 一个技能：一段写给 Agent 的工作手册。
///
/// 目录约定（与 Claude Code / Codex 的 skills 保持一致，方便直接搬别人的）：
///
/// ```
/// <项目根>/.forgeai/skills/<id>/SKILL.md
/// ```
///
/// `SKILL.md` 用 YAML front matter 声明元信息，正文就是给 Agent 的说明书：
///
/// ```
/// ---
/// name: 提交规范
/// description: 生成符合 Conventional Commits 的提交信息
/// enabled: true
/// ---
/// 1. 先 git status ...
/// ```
class Skill {
  const Skill({
    required this.id,
    required this.name,
    required this.description,
    required this.content,
    this.enabled = true,
    this.path = '',
  });

  /// 目录名，作为稳定标识（也是 API 里的 id）。
  final String id;
  final String name;
  final String description;

  /// 正文（不含 front matter）。
  final String content;
  final bool enabled;

  /// SKILL.md 的绝对路径，便于让 Agent 自己去读全文。
  final String path;

  int get chars => content.length;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'name': name,
        'description': description,
        'enabled': enabled,
        'chars': chars,
        'path': path,
      };

  Skill copyWith({String? name, String? description, String? content, bool? enabled}) =>
      Skill(
        id: id,
        name: name ?? this.name,
        description: description ?? this.description,
        content: content ?? this.content,
        enabled: enabled ?? this.enabled,
        path: path,
      );
}

/// 技能库：扫描、增删改、生成给 Agent 看的提示词片段。
///
/// 放项目里的原因：技能通常和项目强相关（提交规范、发布流程、内部 API 约定），
/// 跟着仓库走、能提交进 git，团队共享；不依赖宿主的全局目录。
class SkillRegistry {
  SkillRegistry({required String root, String subdir = '.forgeai/skills'})
      : root = _normalize(root),
        subdir = subdir;

  final String root;
  final String subdir;

  static String _normalize(String p) {
    String s = p.replaceAll('\\', '/');
    while (s.length > 1 && s.endsWith('/')) {
      s = s.substring(0, s.length - 1);
    }
    return s;
  }

  /// 技能目录（绝对路径）。
  String get dir => '$root/$subdir';

  static const int maxContentChars = 20000;

  /// id 只允许字母（含中文）、数字、`-`、`_`，拒绝 `/`、`\`、`.`，
  /// 防止写文件时路径穿越。
  static final RegExp _idPattern =
      RegExp(r'^[\p{L}\p{N}][\p{L}\p{N}_-]{0,63}$', unicode: true);

  static bool isValidId(String id) => _idPattern.hasMatch(id);

  static String slugify(String name) {
    final String s = name
        .toLowerCase()
        .replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), '-')
        .replaceAll(RegExp(r'^-+|-+$'), '');
    // 纯中文名没有 ascii 时退化成时间戳，避免空 id。
    if (s.isEmpty) return 'skill-${DateTime.now().millisecondsSinceEpoch}';
    return s.length > 40 ? s.substring(0, 40) : s;
  }

  /// 扫描全部技能，按名称排序。目录不存在时返回空表。
  List<Skill> scan() {
    final Directory d = Directory(dir);
    if (!d.existsSync()) return const <Skill>[];
    final List<Skill> out = <Skill>[];
    for (final FileSystemEntity e in d.listSync(followLinks: false)) {
      if (e is! Directory) continue;
      final String id = e.path.split('/').last;
      if (!isValidId(id)) continue;
      final File f = File('${e.path}/SKILL.md');
      if (!f.existsSync()) continue;
      try {
        out.add(_parse(id, f.readAsStringSync(), f.path));
      } catch (_) {
        continue;
      }
    }
    out.sort((Skill a, Skill b) {
      // 启用的排前面，再按名字。
      if (a.enabled != b.enabled) return a.enabled ? -1 : 1;
      return a.name.compareTo(b.name);
    });
    return out;
  }

  Skill? read(String id) {
    if (!isValidId(id)) return null;
    final File f = File('$dir/$id/SKILL.md');
    if (!f.existsSync()) return null;
    return _parse(id, f.readAsStringSync(), f.path);
  }

  /// 新建或更新。id 为空时按名称生成；重名自动加后缀。
  Future<Skill> save({
    String? id,
    required String name,
    String description = '',
    required String content,
    bool enabled = true,
  }) async {
    final String trimmedName = name.trim();
    if (trimmedName.isEmpty) {
      throw ArgumentError('技能名称不能为空');
    }
    String target = (id == null || id.trim().isEmpty)
        ? _uniqueId(slugify(trimmedName))
        : id.trim().toLowerCase();
    if (!isValidId(target)) {
      throw ArgumentError('技能 id 只能包含字母、数字、- 和 _');
    }
    if (content.length > maxContentChars) {
      throw ArgumentError('技能正文过长（上限 $maxContentChars 字符）');
    }
    final Directory d = Directory('$dir/$target');
    if (!d.existsSync()) d.createSync(recursive: true);
    final File f = File('${d.path}/SKILL.md');
    await f.writeAsString(_serialize(
      name: trimmedName,
      description: description.trim(),
      content: content,
      enabled: enabled,
    ));
    return Skill(
      id: target,
      name: trimmedName,
      description: description.trim(),
      content: content,
      enabled: enabled,
      path: f.path,
    );
  }

  Future<bool> delete(String id) async {
    if (!isValidId(id)) return false;
    final Directory d = Directory('$dir/$id');
    if (!d.existsSync()) return false;
    await d.delete(recursive: true);
    return true;
  }

  Future<Skill?> setEnabled(String id, bool enabled) async {
    final Skill? cur = read(id);
    if (cur == null) return null;
    final File f = File('$dir/$id/SKILL.md');
    await f.writeAsString(_serialize(
      name: cur.name,
      description: cur.description,
      content: cur.content,
      enabled: enabled,
    ));
    return cur.copyWith(enabled: enabled);
  }

  /// 拼进系统提示词的部分：默认给"名字 + 描述 + 正文"，
  /// 总预算用完后只留名字和路径，让 Agent 需要时自己 fs.read 全文。
  /// 关闭的技能不出现。
  String promptSection({int maxChars = 6000, int perSkillChars = 1800}) {
    final List<Skill> enabled = scan().where((Skill s) => s.enabled).toList();
    if (enabled.isEmpty) return '';
    final StringBuffer sb = StringBuffer()
      ..writeln('可用技能（项目已启用的工作手册。任务命中某个技能时，'
          '必须按它的步骤执行，不要凭习惯自创流程）：');
    int budget = maxChars;
    for (final Skill s in enabled) {
      final String head = '- ${s.name}：${s.description.isEmpty ? '（无描述）' : s.description}';
      if (head.length > budget) break;
      sb.writeln(head);
      budget -= head.length;
      if (s.content.isEmpty) continue;
      final String body = s.content.length > perSkillChars
          ? '${s.content.substring(0, perSkillChars)}\n…（已截断，全文见 ${s.path}）'
          : s.content;
      if (body.length + 4 <= budget) {
        sb
          ..writeln('  ```')
          ..writeln(body.trimRight())
          ..writeln('  ```');
        budget -= body.length + 4;
      } else {
        sb.writeln('  正文见 ${s.path}，需要时先用 fs.read 读取再动手。');
      }
    }
    return sb.toString().trimRight();
  }

  String _uniqueId(String base) {
    String candidate = base;
    int i = 2;
    while (Directory('$dir/$candidate').existsSync()) {
      candidate = '$base-$i';
      i++;
      if (i > 999) break;
    }
    return candidate;
  }

  static Skill _parse(String id, String raw, String path) {
    final String text = raw.replaceAll('\r\n', '\n');
    String name = id;
    String description = '';
    bool enabled = true;
    String body = text;
    if (text.startsWith('---')) {
      final int end = text.indexOf('\n---', 3);
      if (end > 0) {
        final String head = text.substring(3, end);
        body = text.substring(end + 4).replaceFirst(RegExp(r'^\n'), '');
        for (final String line in head.split('\n')) {
          final int c = line.indexOf(':');
          if (c <= 0) continue;
          final String k = line.substring(0, c).trim().toLowerCase();
          String v = line.substring(c + 1).trim();
          if (v.length >= 2 &&
              ((v.startsWith('"') && v.endsWith('"')) ||
                  (v.startsWith("'") && v.endsWith("'")))) {
            v = v.substring(1, v.length - 1);
          }
          if (k == 'name' && v.isNotEmpty) name = v;
          if (k == 'description') description = v;
          if (k == 'enabled') enabled = !(v == 'false' || v == '0' || v == 'no');
        }
      }
    }
    return Skill(
      id: id,
      name: name,
      description: description,
      content: body.trimRight(),
      enabled: enabled,
      path: path,
    );
  }

  static String _serialize({
    required String name,
    required String description,
    required String content,
    required bool enabled,
  }) {
    final StringBuffer sb = StringBuffer()
      ..writeln('---')
      ..writeln('name: ${_yamlScalar(name)}')
      ..writeln('description: ${_yamlScalar(description)}')
      ..writeln('enabled: $enabled')
      ..writeln('---')
      ..writeln()
      ..writeln(content.trimRight())
      ..writeln();
    return sb.toString();
  }

  /// 描述里常有冒号、引号，统一走 JSON 字符串（YAML 双引号风格兼容）。
  static String _yamlScalar(String v) {
    final String s = v.replaceAll('\n', ' ').trim();
    if (s.isEmpty) return '""';
    return jsonEncode(s);
  }
}
