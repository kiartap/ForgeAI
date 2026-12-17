import 'dart:convert';
import 'dart:io';

import 'package:forgeai_core/forgeai_core.dart';
import 'package:forgeai_core/src/security/secret_store.dart';
import 'package:test/test.dart';

/// 用一个本地假上游验证主动探测：上游可以「校验枚举」也可以「忽略参数」。
Future<HttpServer> _fakeUpstream({
  required Set<String> accepted,
  required bool validates,
}) async {
  final HttpServer server = await HttpServer.bind('127.0.0.1', 0);
  server.listen((HttpRequest req) async {
    final String body = await utf8.decoder.bind(req).join();
    String effort = '';
    try {
      effort = (jsonDecode(body) as Map<String, dynamic>)['reasoning_effort']
              as String? ??
          '';
    } catch (_) {}
    if (validates && !accepted.contains(effort)) {
      req.response.statusCode = 400;
      req.response.write(jsonEncode(<String, dynamic>{
        'error': <String, dynamic>{'message': 'Invalid request parameters'},
      }));
    } else {
      req.response.write(jsonEncode(<String, dynamic>{
        'choices': <Map<String, dynamic>>[
          <String, dynamic>{
            'message': <String, dynamic>{'role': 'assistant', 'content': 'ok'},
            'finish_reason': 'stop',
          },
        ],
      }));
    }
    await req.response.close();
  });
  return server;
}

ModelConfig _cfg(HttpServer s) => ModelConfig(
      id: 'probe',
      name: 'probe',
      baseUrl: 'http://127.0.0.1:${s.port}/v1',
      apiKeyRef: 'k',
      modelId: 'm',
      timeout: const Duration(seconds: 10),
    );

Future<ModelClient> _client() async {
  final SecretStore secrets =
      InMemorySecretStore(machineSeed: 'seedseedseedseed');
  await secrets.setEncrypted('k', 'sk-test');
  return ModelClient(secrets: secrets, logger: Logger());
}

void main() {
  test('上游校验枚举时，只收下 200 的档位', () async {
    final HttpServer s = await _fakeUpstream(
      accepted: <String>{'minimal', 'low', 'high'},
      validates: true,
    );
    try {
      final ModelClient c = await _client();
      final EffortProbeResult r = await c.probeReasoningEfforts(_cfg(s));
      expect(r.verdict, 'ok');
      expect(r.efforts, containsAll(<String>['minimal', 'low', 'high']));
      expect(r.efforts, isNot(contains('medium')));
      expect(r.efforts, isNot(contains('xhigh')));
    } finally {
      await s.close(force: true);
    }
  });

  test('上游忽略参数时明确说 ignored，不瞎报档位', () async {
    final HttpServer s = await _fakeUpstream(
      accepted: <String>{},
      validates: false,
    );
    try {
      final ModelClient c = await _client();
      final EffortProbeResult r = await c.probeReasoningEfforts(_cfg(s));
      expect(r.verdict, 'ignored');
      expect(r.efforts, isEmpty);
      expect(r.note, contains('忽略'));
    } finally {
      await s.close(force: true);
    }
  });

  test('上游不可达时给出可读错误，不抛异常', () async {
    final HttpServer s = await HttpServer.bind('127.0.0.1', 0);
    final int port = s.port;
    await s.close(force: true);
    final ModelClient c = await _client();
    final EffortProbeResult r = await c.probeReasoningEfforts(ModelConfig(
      id: 'probe',
      name: 'probe',
      baseUrl: 'http://127.0.0.1:$port/v1',
      apiKeyRef: 'k',
      modelId: 'm',
      timeout: const Duration(seconds: 3),
      maxRetries: 0,
    ));
    expect(r.verdict, 'error');
    expect(r.efforts, isEmpty);
  });
}
