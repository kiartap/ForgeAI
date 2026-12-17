import 'dart:convert';
import 'dart:io';

import 'package:forgeai_core/forgeai_core.dart';
import 'package:test/test.dart';

void main() {
  late Directory tmp;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('forgeai_envrec_');
  });

  tearDown(() async {
    if (tmp.existsSync()) await tmp.delete(recursive: true);
  });

  test('登记后能读回，同名覆盖成最新一条', () async {
    final EnvRecord rec = EnvRecord(tmp.path);
    await rec.add(<EnvRecordEntry>[
      const EnvRecordEntry(name: 'jq', command: 'env.install jq'),
      const EnvRecordEntry(name: 'rg', command: 'curl -L rg.tar.gz'),
    ]);
    expect(rec.load().map((EnvRecordEntry e) => e.name), <String>['jq', 'rg']);

    await rec.add(<EnvRecordEntry>[
      const EnvRecordEntry(
          name: 'jq', command: 'curl -L jq-linux64', note: '1.7.1'),
    ]);
    final List<EnvRecordEntry> all = rec.load();
    expect(all, hasLength(2), reason: '同名不该新增一条');
    expect(all.first.command, 'curl -L jq-linux64');
    expect(all.first.note, '1.7.1');
  });

  test('文件不存在 / 内容损坏时返回空表，不抛', () async {
    final EnvRecord rec = EnvRecord(tmp.path);
    expect(rec.load(), isEmpty);
    File('${tmp.path}/env.json').writeAsStringSync('{ 坏掉的 json');
    expect(rec.load(), isEmpty);
  });

  test('没有数据目录时不炸，也写不了文件', () async {
    final EnvRecord rec = EnvRecord('');
    expect(rec.load(), isEmpty);
    await rec.add(<EnvRecordEntry>[const EnvRecordEntry(name: 'x')]);
    expect(rec.load(), isEmpty);
  });

  test('toJsonList 标出文件是否真的在 bin 里', () async {
    final Directory bin = Directory('${tmp.path}/bin')..createSync();
    File('${bin.path}/jq').writeAsStringSync('#!/bin/sh\n');
    final EnvRecord rec = EnvRecord(tmp.path);
    await rec.add(<EnvRecordEntry>[
      const EnvRecordEntry(name: 'jq'),
      const EnvRecordEntry(name: 'rg'),
    ]);
    final List<Map<String, dynamic>> view =
        rec.toJsonList(binDir: bin.path);
    final Map<String, dynamic> jq =
        view.firstWhere((Map<String, dynamic> e) => e['name'] == 'jq');
    final Map<String, dynamic> rg =
        view.firstWhere((Map<String, dynamic> e) => e['name'] == 'rg');
    expect(jq['in_bin'], isTrue);
    expect(rg['in_bin'], isFalse);
  });

  test('移除记录只删指定条目', () async {
    final EnvRecord rec = EnvRecord(tmp.path);
    await rec.add(<EnvRecordEntry>[
      const EnvRecordEntry(name: 'a'),
      const EnvRecordEntry(name: 'b'),
    ]);
    await rec.remove(<String>['a']);
    expect(rec.load().map((EnvRecordEntry e) => e.name), <String>['b']);
  });

  test('env.record 工具写进数据目录，env.list 能带出来', () async {
    final AgentToolRegistry reg = AgentToolRegistry();
    final PermissionPolicy policy = PermissionPolicy()
      ..grant(Permission.read)
      ..grant(Permission.write)
      ..grant(Permission.terminal);
    registerSelfConfigTools(reg, policy: policy, dataDir: tmp.path);
    Toolchain.configure(dataDir: tmp.path);

    final ToolInvocationResult rec = await reg.invoke(ToolCall(
      'c1',
      'env.record',
      <String, dynamic>{
        'tools': <dynamic>[
          <String, dynamic>{
            'name': 'jq',
            'command': 'curl -L https://example.com/jq -o bin/jq',
            'source': '静态二进制',
          },
        ],
      },
    ));
    expect(rec.ok, isTrue, reason: rec.error);
    expect((rec.value! as Map<String, dynamic>)['recorded'], <String>['jq']);

    final File f = File('${tmp.path}/env.json');
    expect(f.existsSync(), isTrue);
    final Map<String, dynamic> saved =
        jsonDecode(f.readAsStringSync()) as Map<String, dynamic>;
    final List<dynamic> entries = saved['entries'] as List<dynamic>;
    expect((entries.first as Map<String, dynamic>)['name'], 'jq');

    final ToolInvocationResult listed = await reg.invoke(ToolCall(
        'c2', 'env.list', <String, dynamic>{'only_missing': true}));
    expect(listed.ok, isTrue, reason: listed.error);
    final Map<String, dynamic> out = listed.value! as Map<String, dynamic>;
    final List<dynamic> installed = out['installed'] as List<dynamic>;
    expect(installed, hasLength(1));
    expect((installed.first as Map<String, dynamic>)['name'], 'jq');
    expect(out['bin_dir'], '${tmp.path}/bin');
  });

  group('装不动时的兜底', () {
    test('没有 root 的报错能被识别成静态二进制场景', () {
      final Map<String, String> d =
          Toolchain.diagnoseInstall('sudo: not found', 127);
      expect(d['reason'], contains('root'));
      expect(d['next'], contains('静态二进制'));
    });

    test('源里没这个包 / 网络不通 / 磁盘满分别给出不同下一步', () {
      expect(
          Toolchain.diagnoseInstall(
                  'E: Unable to locate package ffmpeg', 100)['reason'],
          contains('源里没有'));
      expect(
          Toolchain.diagnoseInstall(
                  'Temporary failure resolving archive.ubuntu.com', 100)['reason'],
          contains('网络'));
      expect(
          Toolchain.diagnoseInstall('No space left on device', 1)['reason'],
          contains('磁盘'));
    });

    test('ffmpeg 有静态构建方案，命令里带 bin 目录和 URL', () {
      final Directory tmp2 =
          Directory.systemTemp.createTempSync('forgeai_bin_');
      Toolchain.configure(dataDir: tmp2.path);
      final Map<String, dynamic>? plan = Toolchain.staticPlan('ffmpeg');
      expect(plan, isNotNull);
      expect('${plan!['command']}', contains(tmp2.path));
      expect('${plan['command']}', contains('FFmpeg-Builds'));
      expect('${plan['command']}', contains('chmod +x ffmpeg'));
      expect('${plan['fallback_command']}', contains('johnvansickle.com'),
          reason: '主源拉不动要能换备选源');
      expect('${plan['command']}', isNot(contains('johnvansickle')));
      expect(Toolchain.staticPlan('git'), isNull, reason: '没登记静态方案的类型不该编一个');
      tmp2.deleteSync(recursive: true);
    });
  });
}
