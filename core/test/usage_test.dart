import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:forgeai_core/forgeai_core.dart';
import 'package:test/test.dart';

/// 用量可见：从上游 usage 字段一路传到 AgentResult / 活动流 / 主控汇总。
void main() {
  /// 起一个 SSE mock：第一轮让模型调一次工具，第二轮给出正文与 usage。
  Future<HttpServer> mockUpstream() async {
    final HttpServer server =
        await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((HttpRequest req) async {
      final String body = await utf8.decoder.bind(req).join();
      final Object? decoded = jsonDecode(body);
      bool hasTool = false;
      if (decoded is Map && decoded['messages'] is List) {
        for (final Object? m in decoded['messages'] as List) {
          if (m is Map && m['role'] == 'tool') hasTool = true;
        }
      }
      req.response.headers.contentType =
          ContentType('text', 'event-stream', charset: 'utf-8');
      void emit(Object data) {
        req.response.write('data: ${jsonEncode(data)}\n\n');
      }

      if (!hasTool) {
        emit(<String, dynamic>{
          'choices': <Object>[
            <String, dynamic>{
              'delta': <String, dynamic>{
                'tool_calls': <Object>[
                  <String, dynamic>{
                    'index': 0,
                    'id': 'c1',
                    'type': 'function',
                    'function': <String, dynamic>{
                      'name': 'test_echo',
                      'arguments': '{"text":"hi"}',
                    },
                  },
                ],
              },
            },
          ],
          'usage': <String, dynamic>{
            'prompt_tokens': 100,
            'completion_tokens': 20,
            'total_tokens': 120,
          },
        });
      } else {
        emit(<String, dynamic>{
          'choices': <Object>[
            <String, dynamic>{
              'delta': <String, dynamic>{'content': '已经完成。'},
            },
          ],
        });
        emit(<String, dynamic>{
          'choices': <Object>[],
          'usage': <String, dynamic>{
            'prompt_tokens': 150,
            'completion_tokens': 30,
            'total_tokens': 180,
          },
        });
      }
      req.response.write('data: [DONE]\n\n');
      await req.response.close();
    });
    return server;
  }

  test('TokenUsage 解析与合并', () {
    expect(
      TokenUsage.fromJson(<String, dynamic>{
        'prompt_tokens': 10,
        'completion_tokens': 5,
      })!.total,
      15,
    );
    expect(
      TokenUsage.fromJson(<String, dynamic>{'input_tokens': 3, 'output_tokens': 4})!
          .total,
      7,
    );
    expect(TokenUsage.fromJson(<String, dynamic>{}), isNull);
    expect(TokenUsage.fromJson(null), isNull);

    const TokenUsage a = TokenUsage(prompt: 1000, completion: 200, total: 1200);
    const TokenUsage b = TokenUsage(prompt: 500, completion: 100, total: 600);
    final TokenUsage c = a + b;
    expect(c.prompt, 1500);
    expect(c.completion, 300);
    expect(c.total, 1800);
    expect(c.label, '↑1.5k ↓300');
    expect(TokenUsage.zero.isEmpty, isTrue);
  });

  test('子 Agent 累计 usage，写进 AgentResult 并推送用量活动', () async {
    final HttpServer server = await mockUpstream();
    addTearDown(() => server.close(force: true));

    final SecretStore secrets =
        InMemorySecretStore(machineSeed: 'seedseedseedseed');
    await secrets.setEncrypted('k', 'sk-test');
    final ModelManager models = ModelManager(secrets: SecretStoreRef(secrets));
    await models.configure(
      id: 'mock',
      baseUrl: 'http://127.0.0.1:${server.port}/v1',
      modelId: 'mock',
      apiKey: 'sk-test',
      maxRetries: 0,
    );

    final AgentToolRegistry registry = AgentToolRegistry();
    registry.registerLocal(
      name: 'test.echo',
      description: '回显',
      inputSchema: <String, dynamic>{
        'type': 'object',
        'properties': <String, dynamic>{
          'text': <String, dynamic>{'type': 'string'},
        },
        'required': <String>['text'],
      },
      handler: (Map<String, dynamic> args, {CancelToken? cancel}) async =>
          <String, dynamic>{'text': args['text']},
    );

    final List<Map<String, dynamic>> activities = <Map<String, dynamic>>[];
    final MessageBus bus = MessageBus();
    final SubAgent agent = SubAgent(
      id: 'sub-code',
      role: 'code',
      description: '写代码',
      bus: bus,
      models: models,
      logger: Logger(),
      modelConfigId: 'mock',
      toolRegistry: registry,
    );
    bus.subscribe('all').listen((AgentMessage m) {
      if (m.type != MessageType.status) return;
      final Object? a = m.payload['activity'];
      if (a is Map) activities.add(Map<String, dynamic>.from(a));
    });

    final AgentResult r = await agent.execute(AgentTask(
      id: 't-usage',
      title: '测试',
      description: '调一次工具再收尾',
      role: 'code',
    ));

    expect(r.ok, isTrue, reason: '${r.error}');
    expect(agent.usage.prompt, 250);
    expect(agent.usage.completion, 50);
    expect(agent.usage.total, 300);
    final Object? out = r.output['usage'];
    expect(out, isA<Map>());
    expect((out as Map)['prompt'], 250);

    final List<Map<String, dynamic>> usageActs = activities
        .where((Map<String, dynamic> a) => a['kind'] == 'usage')
        .toList();
    expect(usageActs, isNotEmpty, reason: '应推送用量活动：$activities');
    expect(usageActs.first['text'].toString(), contains('累计'));
  });
}
