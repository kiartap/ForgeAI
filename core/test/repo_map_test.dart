import 'dart:convert';
import 'dart:io';

import 'package:forgeai_core/forgeai_core.dart';
import 'package:test/test.dart';

/// 覆盖「上下文供给」这一层：
///  1. 仓库地图能抽符号、按任务相关度排序、按预算截断、跳过构建目录；
///  2. 项目规约（AGENTS.md / ForgeAI.md）合并读取、超长截断、改动后重读；
///  3. 子 Agent 真的把这段上下文拼进了系统提示词（用 mock 上游抓请求体验证）。
void main() {
  Directory tmp(String name) {
    final Directory d = Directory.systemTemp.createTempSync('fa-$name-');
    addTearDown(() {
      try {
        d.deleteSync(recursive: true);
      } catch (_) {}
    });
    return d;
  }

  void write(Directory root, String rel, String body) {
    final File f = File('${root.path}/$rel');
    f.parent.createSync(recursive: true);
    f.writeAsStringSync(body);
  }

  group('仓库地图', () {
    test('抽取 Dart / JS / Python 的顶层符号', () {
      final Directory root = tmp('skills');
      write(root, 'lib/agents/sub_agent.dart', '''
import 'dart:async';

class SubAgent extends Agent {
  Future<void> execute() async {}
  String _helper(int a) => '';
}

enum Role { code }
''');
      write(root, 'lib/main.dart', 'void main() {}\n');
      write(root, 'web/app.js',
          'export function bootApp() {}\nconst state = 1;\n');
      write(root, 'tools/task.py',
          'def run_task():\n    pass\n\nclass Worker:\n    pass\n');

      final RepoMapBuilder map = RepoMapBuilder(root: root.path);
      final List<FileSymbols> files = map.scan();
      final Map<String, FileSymbols> byPath = <String, FileSymbols>{
        for (final FileSymbols f in files) f.path: f,
      };

      expect(byPath.containsKey('lib/agents/sub_agent.dart'), isTrue);
      expect(
          byPath['lib/agents/sub_agent.dart']!.symbols, contains('SubAgent'));
      expect(byPath['lib/agents/sub_agent.dart']!.symbols, contains('execute'));
      expect(byPath['lib/agents/sub_agent.dart']!.symbols, contains('Role'));
      expect(byPath['web/app.js']!.symbols, contains('bootApp'));
      expect(byPath['tools/task.py']!.symbols, contains('run_task'));
      expect(byPath['tools/task.py']!.symbols, contains('Worker'));
    });

    test('按任务文本排序：提到 sub_agent 时该文件排第一', () {
      final Directory root = tmp('rank');
      write(root, 'lib/agents/sub_agent.dart', 'class SubAgent {}\n');
      write(root, 'lib/ui/home_page.dart', 'class HomePage {}\n');
      write(root, 'lib/ui/theme.dart', 'class Theme {}\n');

      final String out = RepoMapBuilder(root: root.path)
          .build('修改 sub_agent 里的 SubAgent，让它支持流式输出');
      final int agentAt = out.indexOf('lib/agents/sub_agent.dart');
      final int homeAt = out.indexOf('lib/ui/home_page.dart');
      expect(agentAt, greaterThanOrEqualTo(0));
      expect(homeAt == -1 || agentAt < homeAt, isTrue,
          reason: '相关文件应排在前面：\n$out');
    });

    test('预算截断并提示剩余文件数', () {
      final Directory root = tmp('budget');
      for (int i = 0; i < 30; i++) {
        write(root, 'lib/module_$i.dart', 'class Module$i {}\n');
      }
      final String out =
          RepoMapBuilder(root: root.path).build('随便改点什么', maxChars: 300);
      expect(out.length, lessThan(600));
      expect(out, contains('未列出'));
    });

    test('跳过 build / node_modules / .git 与超长文件', () {
      final Directory root = tmp('skip');
      write(root, 'lib/keep.dart', 'class Keep {}\n');
      write(root, 'build/gen.dart', 'class Generated {}\n');
      write(root, 'node_modules/pkg/index.js', 'function nope() {}\n');
      write(root, '.git/hooks/x.py', 'def nope():\n    pass\n');
      write(root, 'lib/huge.dart', 'class Huge {}\n${'// pad\n' * 40000}');

      final String out = RepoMapBuilder(root: root.path).build('keep');
      expect(out, contains('lib/keep.dart'));
      expect(out, isNot(contains('build/gen.dart')));
      expect(out, isNot(contains('node_modules')));
      expect(out, isNot(contains('.git/')));
      expect(out, isNot(contains('class Huge')));
    });

    test('invalidate 之后能立刻看到新文件', () {
      final Directory root = tmp('inv');
      write(root, 'lib/a.dart', 'class A {}\n');
      final RepoMapBuilder map = RepoMapBuilder(root: root.path);
      expect(map.build('b'), isNot(contains('lib/b.dart')));
      write(root, 'lib/b.dart', 'class Bee {}\n');
      RepoMapBuilder.invalidate(root.path);
      expect(map.build('b'), contains('lib/b.dart'));
    });
  });

  group('项目规约', () {
    test('合并 AGENTS.md 与 ForgeAI.md，并标注来源', () {
      final Directory root = tmp('rules');
      write(root, 'AGENTS.md', '# 规则\n所有回复用中文。\n');
      write(root, 'ForgeAI.md', '## 补充\n提交前必须跑测试。\n');
      final WorkspaceContext ctx = WorkspaceContext(root: root.path);
      final String rules = ctx.instructions;
      expect(rules, contains('[来源：AGENTS.md]'));
      expect(rules, contains('所有回复用中文'));
      expect(rules, contains('[来源：ForgeAI.md]'));
      expect(rules, contains('提交前必须跑测试'));
    });

    test('超长规约被截断，不会撑爆上下文', () {
      final Directory root = tmp('rules-long');
      write(root, 'AGENTS.md', 'A' * 40000);
      final String rules = WorkspaceContext(root: root.path).instructions;
      expect(
          rules.length, lessThan(WorkspaceContext.maxInstructionChars + 200));
      expect(rules, contains('已截断'));
    });

    test('规约文件变化后会重新读取', () {
      final Directory root = tmp('rules-live');
      write(root, 'AGENTS.md', '旧规则');
      final WorkspaceContext ctx = WorkspaceContext(root: root.path);
      expect(ctx.instructions, contains('旧规则'));
      write(root, 'AGENTS.md', '新规则比旧的更长一些');
      expect(ctx.instructions, contains('新规则比旧的更长一些'));
    });

    test('forTask 同时给出规约与结构，并带写盘约束', () {
      final Directory root = tmp('fortask');
      write(root, 'AGENTS.md', '必须使用 2 空格缩进。');
      write(root, 'lib/main.dart', 'class App {}\n');
      final String ctx = WorkspaceContext(root: root.path).forTask('改 App');
      expect(ctx, contains('项目规约'));
      expect(ctx, contains('必须使用 2 空格缩进'));
      expect(ctx, contains('项目结构'));
      expect(ctx, contains('lib/main.dart'));
      expect(ctx, contains('fs.list'));
    });
  });

  group('注入子 Agent 系统提示词', () {
    test('contextProvider 的内容真的进了 system message', () async {
      final Directory root = tmp('inject');
      write(root, 'AGENTS.md', '本仓库规则：先读后改。');
      write(root, 'lib/agents/sub_agent.dart', 'class SubAgent {}\n');

      String? capturedSystem;
      final HttpServer server =
          await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((HttpRequest req) async {
        final String body = await utf8.decoder.bind(req).join();
        final Object? decoded = jsonDecode(body);
        if (decoded is Map) {
          final Object? msgs = decoded['messages'];
          if (msgs is List) {
            for (final Object? m in msgs) {
              if (m is Map && m['role'] == 'system') {
                capturedSystem = (m['content'] ?? '').toString();
              }
            }
          }
        }
        req.response.headers.contentType =
            ContentType('text', 'event-stream', charset: 'utf-8');
        req.response
            .write('data: {"choices":[{"delta":{"content":"做完了"}}]}\n\n');
        req.response.write('data: [DONE]\n\n');
        await req.response.close();
      });

      final SecretStore secrets =
          InMemorySecretStore(machineSeed: 'seedseedseedseed');
      await secrets.setEncrypted('k', 'sk-test');
      final ModelManager models =
          ModelManager(secrets: SecretStoreRef(secrets));
      await models.configure(
        id: 'mock',
        baseUrl: 'http://127.0.0.1:${server.port}/v1',
        modelId: 'mock',
        apiKey: 'sk-test',
        maxRetries: 0,
      );

      final WorkspaceContext ctx = WorkspaceContext(root: root.path);
      final SubAgent agent = SubAgent(
        id: 'sub-code',
        role: 'code',
        description: '写代码',
        bus: MessageBus(),
        models: models,
        logger: Logger(),
        modelConfigId: 'mock',
        contextProvider: (String taskText) => ctx.forTask(taskText),
      );
      final AgentResult r = await agent.execute(AgentTask(
        id: 't-inject',
        title: '改 SubAgent',
        description: '让 SubAgent 支持注入上下文',
        role: 'code',
      ));
      await server.close(force: true);

      expect(r.ok, isTrue, reason: '${r.error}');
      expect(capturedSystem, isNotNull);
      expect(capturedSystem, contains('本仓库规则：先读后改'));
      expect(capturedSystem, contains('项目结构'));
      expect(capturedSystem, contains('lib/agents/sub_agent.dart'));
    });
  });
}
