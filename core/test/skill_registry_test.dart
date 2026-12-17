import 'dart:io';

import 'package:forgeai_core/forgeai_core.dart';
import 'package:test/test.dart';

void main() {
  late Directory tmp;
  late SkillRegistry reg;

  setUp(() async {
    tmp = Directory.systemTemp.createTempSync('fa_skill_');
    reg = SkillRegistry(root: tmp.path);
  });

  tearDown(() => tmp.deleteSync(recursive: true));

  test('保存后落盘成 .forgeai/skills/<id>/SKILL.md，且能从 front matter 读回', () async {
    final Skill s = await reg.save(
      name: '提交规范',
      description: '生成 Conventional Commits 格式的提交信息：type(scope): subject',
      content: '1. 先 git status\n2. 再写提交信息',
    );
    expect(SkillRegistry.isValidId(s.id), isTrue);
    final File f = File('${reg.dir}/${s.id}/SKILL.md');
    expect(f.existsSync(), isTrue);
    final String raw = f.readAsStringSync();
    expect(raw.startsWith('---'), isTrue);
    expect(raw.contains('enabled: true'), isTrue);

    final List<Skill> all = reg.scan();
    expect(all.length, 1);
    expect(all.first.name, '提交规范');
    // 描述里的冒号不能把解析截断
    expect(all.first.description, startsWith('生成 Conventional Commits'));
    expect(all.first.content, contains('git status'));
    expect(all.first.chars, greaterThan(0));
  });

  test('停用的技能不进提示词；scan 把启用的排前面', () async {
    await reg.save(name: 'B 技能', description: 'b', content: 'b 正文');
    final Skill a = await reg.save(name: 'A 技能', description: 'a', content: 'a 正文');
    await reg.setEnabled(a.id, false);

    final List<Skill> all = reg.scan();
    expect(all.first.enabled, isTrue);
    expect(reg.read(a.id)!.enabled, isFalse);

    final String prompt = reg.promptSection();
    expect(prompt, isNot(contains('A 技能')));
    expect(prompt, contains('B 技能'));
    // 默认只给索引，正文让执行者按需 skill.read，避免每次都塞一遍无关手册。
    expect(prompt, isNot(contains('b 正文')));
    expect(prompt, contains('skill.read'));
  });

  test('需要内联正文时按预算截断，并指向 skill.read', () async {
    final String long = List<String>.generate(400, (int i) => '步骤 $i：做点什么').join('\n');
    await reg.save(name: '长技能', description: '很长', content: long);
    final String prompt = reg.promptSection(inlineBody: true);
    expect(prompt, contains('长技能'));
    expect(prompt, contains('已截断'));
    expect(prompt, contains('skill.read'));
    expect(prompt.length, lessThan(long.length));
  });

  test('重名自动加后缀，删除后目录消失', () async {
    final Skill a = await reg.save(name: 'review', content: 'x');
    final Skill b = await reg.save(name: 'review', content: 'y');
    expect(b.id, isNot(a.id));
    expect(reg.scan().length, 2);
    expect(await reg.delete(a.id), isTrue);
    expect(Directory('${reg.dir}/${a.id}').existsSync(), isFalse);
    expect(reg.scan().length, 1);
    expect(await reg.delete('..'), isFalse);
  });

  test('WorkspaceContext.forTask 把技能带进上下文，主控计划只带名字和描述', () async {
    await reg.save(name: '发布流程', description: '打 tag 前要跑测试', content: '1. dart test\n2. git tag');
    final WorkspaceContext ctx = WorkspaceContext(root: tmp.path);
    final String task = ctx.forTask('准备发布');
    expect(task, contains('项目技能'));
    expect(task, contains('发布流程'));

    final String plan = ctx.forPlan('准备发布');
    expect(plan, contains('发布流程'));
    expect(plan, isNot(contains('git tag')));
  });

  test('非法正文长度/空名称被拒绝', () async {
    expect(() => reg.save(name: '   ', content: 'x'), throwsArgumentError);
    expect(
      () => reg.save(name: 'x', content: 'a' * (SkillRegistry.maxContentChars + 1)),
      throwsArgumentError,
    );
  });
}
