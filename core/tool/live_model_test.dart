/// 真实模型接口集成测试（手动运行，不纳入单元测试）。
///
/// 通过环境变量注入配置，避免在源码中硬编码 API Key：
///   FORGEAI_BASE_URL   OpenAI 兼容 Base URL（必填）
///   FORGEAI_API_KEY    API Key（必填，仅存内存，不落盘、不打印）
///   FORGEAI_MODEL_ID   模型 ID（必填）
///   FORGEAI_TIMEOUT    超时秒数（可选，默认 60）
///
/// 运行：
///   FORGEAI_BASE_URL=... FORGEAI_API_KEY=... FORGEAI_MODEL_ID=... \
///     dart run tool/live_model_test.dart
///
/// 验证项：连接测试、模型列表、非流式补全、流式补全。
/// 输出中的 Key 一律脱敏，绝不打印明文。

import 'dart:io';

import 'package:forgeai_core/forgeai_core.dart';

Future<void> main() async {
  final String? baseUrl = Platform.environment['FORGEAI_BASE_URL'];
  final String? apiKey = Platform.environment['FORGEAI_API_KEY'];
  final String? modelId = Platform.environment['FORGEAI_MODEL_ID'];
  final int timeout =
      int.tryParse(Platform.environment['FORGEAI_TIMEOUT'] ?? '60') ?? 60;

  if (baseUrl == null || apiKey == null || modelId == null) {
    stderr.writeln('缺少环境变量：FORGEAI_BASE_URL / FORGEAI_API_KEY / FORGEAI_MODEL_ID');
    exitCode = 2;
    return;
  }

  final Logger logger = Logger();
  // 密钥仅存入内存并加密，测试结束随进程销毁，不写入任何文件。
  final InMemorySecretStore secrets =
      InMemorySecretStore(machineSeed: 'live-test-seed-${DateTime.now().millisecondsSinceEpoch}');
  await secrets.setEncrypted('model/live/key', apiKey);

  final ModelConfig cfg = ModelConfig(
    id: 'live',
    name: 'live-test',
    baseUrl: baseUrl,
    apiKeyRef: 'model/live/key',
    modelId: modelId,
    temperature: 0,
    maxTokens: 128,
    timeout: Duration(seconds: timeout),
    maxRetries: 1,
  );
  final ModelClient client = ModelClient(secrets: secrets, logger: logger);

  int failed = 0;
  Future<void> run(String name, Future<void> Function() body) async {
    final Stopwatch sw = Stopwatch()..start();
    try {
      await body();
      sw.stop();
      stdout.writeln('[PASS] $name (${sw.elapsedMilliseconds}ms)');
    } catch (e) {
      sw.stop();
      failed++;
      stdout.writeln('[FAIL] $name (${sw.elapsedMilliseconds}ms): ${Logger.redact(e.toString())}');
    }
  }

  stdout.writeln('目标: $baseUrl  |  模型: $modelId  |  Key: sk-***${apiKey.substring(apiKey.length > 8 ? apiKey.length - 4 : 0)}');
  stdout.writeln('────────────────────────────────────────');

  await run('连接测试 testConnection', () async {
    final bool ok = await client.testConnection(cfg);
    if (!ok) throw StateError('连接测试返回 false');
  });

  await run('模型列表 fetchModels', () async {
    final List<String> models = await client.fetchModels(cfg);
    if (models.isEmpty) throw StateError('模型列表为空');
    stdout.writeln('       模型: ${models.join(', ')}');
  });

  await run('非流式补全 complete', () async {
    final String answer = await client.complete(cfg, '只回复四个字：测试成功');
    if (answer.trim().isEmpty) throw StateError('返回内容为空');
    stdout.writeln('       回复: ${answer.trim()}');
  });

  await run('流式补全 stream', () async {
    final StringBuffer buf = StringBuffer();
    int chunks = 0;
    bool done = false;
    await for (final StreamChunk c in client.stream(cfg, '用一句话介绍你自己')) {
      if (c.done) {
        done = true;
        break;
      }
      buf.write(c.delta);
      chunks++;
    }
    if (buf.isEmpty) throw StateError('流式无内容');
    stdout.writeln('       分片: $chunks, done=$done');
    stdout.writeln('       回复: ${buf.toString().trim()}');
  });

  stdout.writeln('────────────────────────────────────────');
  if (failed == 0) {
    stdout.writeln('结果: 全部通过 ✅');
  } else {
    stdout.writeln('结果: $failed 项失败 ❌');
    exitCode = 1;
  }
}
