import 'dart:convert';
import 'dart:io';

import 'package:forgeai_core/forgeai_core.dart';
import 'package:test/test.dart';

/// 上游 /models 可能以多种字段声明思考档位；这里覆盖解析与未知字段的兼容。
void main() {
  group('思考档位解析', () {
    test('识别 supported_reasoning_efforts / 嵌套 capabilities / 对象数组', () {
      final List<String> a = extractReasoningEfforts(<String, dynamic>{
        'id': 'm1',
        'supported_reasoning_efforts': <String>['low', 'high'],
      });
      expect(a, <String>['low', 'high']);

      final List<String> b = extractReasoningEfforts(<String, dynamic>{
        'id': 'm2',
        'capabilities': <String, dynamic>{
          'reasoning': <String, dynamic>{
            'effort_levels': <Map<String, dynamic>>[
              <String, dynamic>{'id': 'minimal'},
              <String, dynamic>{'id': 'ultra'},
            ],
          },
        },
      });
      expect(b, <String>['minimal', 'ultra']);

      final List<String> c = extractReasoningEfforts(<String, dynamic>{
        'id': 'm3',
        'thinking_levels': 'low, medium, xhigh',
      });
      expect(c, <String>['low', 'medium', 'xhigh']);

      expect(
          extractReasoningEfforts(<String, dynamic>{'id': 'plain'}), isEmpty);
    });

    test('本地 mock 上游：返回模型 ID 与档位，未声明的返回空', () async {
      final HttpServer server =
          await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((HttpRequest req) {
        req.response.headers.contentType = ContentType.json;
        req.response.write(jsonEncode(<String, dynamic>{
          'object': 'list',
          'data': <Map<String, dynamic>>[
            <String, dynamic>{
              'id': 'smart-model',
              'supported_reasoning_efforts': <String>['low', 'xhigh'],
            },
            <String, dynamic>{'id': 'plain-model'},
          ],
        }));
        req.response.close();
      });
      final SecretStore secrets =
          InMemorySecretStore(machineSeed: 'seedseedseedseed');
      await secrets.setEncrypted('k', 'sk-test');
      final ModelClient client =
          ModelClient(secrets: secrets, logger: Logger());
      final ModelConfig cfg = ModelConfig(
        id: 'mock',
        name: 'mock',
        baseUrl: 'http://127.0.0.1:${server.port}/v1',
        apiKeyRef: 'k',
        modelId: 'smart-model',
        timeout: const Duration(seconds: 10),
      );

      final List<RemoteModelInfo> list =
          await client.fetchModelCapabilities(cfg);
      expect(list.map((RemoteModelInfo m) => m.id).toList(),
          <String>['smart-model', 'plain-model']);
      expect(list.first.reasoningEfforts, <String>['low', 'xhigh']);
      expect(list.last.reasoningEfforts, isEmpty);

      await server.close(force: true);
    });

    test('ModelConfig 保存并还原档位与可用模型；空档位表示模型默认', () {
      const ModelConfig cfg = ModelConfig(
        id: 'd',
        name: '默认模型',
        baseUrl: 'http://x/v1',
        apiKeyRef: 'k',
        modelId: 'smart-model',
        thinkingLevel: 'xhigh',
        availableModels: <String>['smart-model', 'plain-model'],
        reasoningEfforts: <String>['low', ' ,xhigh', 'high'],
      );
      expect(cfg.thinkingLevel, 'xhigh');
      expect(cfg.effortOptions, <String>['low', 'xhigh', 'high']);

      final ModelConfig back = ModelConfig.fromJson(cfg.toJson());
      expect(back.effortOptions, cfg.effortOptions);
      expect(back.availableModels, cfg.availableModels);
      expect(back.thinkingLevel, 'xhigh');

      const ModelConfig plain = ModelConfig(
        id: 'd',
        name: '默认模型',
        baseUrl: 'http://x/v1',
        apiKeyRef: 'k',
        modelId: 'm',
        thinkingLevel: '',
      );
      expect(plain.thinkingLevel, 'default');
    });
  });
}
