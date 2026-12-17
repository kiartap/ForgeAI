/// OpenAI 兼容接口客户端。
///
/// 支持：连接测试、流式输出、模型列表（服务支持时）、超时、重试、取消、错误提示。
/// 默认只向用户配置的 Base URL 发送请求，不自动上传用户代码。
/// 使用 dart:io HttpClient，不绑定第三方网络库。
///
/// 稳定性约定：
///  - 连接、响应头、响应体读取都受 `timeout` 约束；
///  - 只重试可恢复错误（网络、超时、HTTP 408/429/5xx）；4xx 业务错误立即失败；
///  - 传入 [CancelToken] 后可随时中止进行中的请求（任务取消）。

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'model_config.dart';
import '../runtime/cancellation.dart';
import '../security/secret_store.dart';
import '../tools/logger.dart';

class ModelCallException implements Exception {
  final String message;
  final int? statusCode;

  /// 是否为用户主动取消。
  final bool cancelled;

  ModelCallException(this.message, {this.statusCode, this.cancelled = false});

  factory ModelCallException.cancelled() =>
      ModelCallException('请求已取消', cancelled: true);

  @override
  String toString() => 'ModelCallException: $message';
}

/// 一条图片附件。模型看到的是 data URL，宿主看到的是同一个字符串。
///
/// 图片只在"模型真的要看"时才进对话（由 `img.view` 工具带回），
/// 不随每条消息硬塞，否则一轮上下文里全是 base64。
class ChatImage {
  /// `data:image/png;base64,...`
  final String dataUrl;

  /// 图片在项目里的相对路径（给事件流、日志用，不给模型）。
  final String? path;

  /// 一句话说明这张图是什么（可选）。
  final String? caption;

  const ChatImage(this.dataUrl, {this.path, this.caption});

  /// 从 Anthropic / OpenAI 的图片块里取回来。
  static ChatImage? fromUrl(Object? url) {
    if (url is Map) {
      final Object? u = url['url'];
      if (u is String && u.startsWith('data:')) {
        return ChatImage(u, path: url['path']?.toString());
      }
      return null;
    }
    if (url is String && url.startsWith('data:')) return ChatImage(url);
    return null;
  }
}

class ChatMessage {
  final String role;
  final String content;

  /// 随这条消息一起发给模型的图片（只有 user 消息会带）。
  final List<ChatImage> images;

  /// assistant 消息携带的工具调用（function calling）。
  final List<ToolCall>? toolCalls;

  /// role=tool 时对应的工具调用 id，回灌结果用。
  final String? toolCallId;

  const ChatMessage(
    this.role,
    this.content, {
    this.toolCalls,
    this.toolCallId,
    this.images = const <ChatImage>[],
  });

  /// 工具结果消息。
  factory ChatMessage.toolResult(String callId, String content) =>
      ChatMessage('tool', content, toolCallId: callId);

  /// 从存储 / API JSON 恢复消息（兼容 OpenAI 的 tool_calls 结构）。
  factory ChatMessage.fromJson(Map<dynamic, dynamic> json) {
    final Object? rawCalls = json['tool_calls'];
    List<ToolCall>? calls;
    if (rawCalls is List) {
      final List<ToolCall> parsed = rawCalls
          .whereType<Map>()
          .map((Map e) => ToolCall.fromJson(Map<dynamic, dynamic>.from(e)))
          .where((ToolCall t) => t.name.isNotEmpty)
          .toList(growable: false);
      if (parsed.isNotEmpty) calls = parsed;
    }
    final Object? rawId = json['tool_call_id'];
    final Object? rawContent = json['content'];
    String text = '';
    final List<ChatImage> images = <ChatImage>[];
    if (rawContent is List) {
      for (final Object? part in rawContent) {
        if (part is! Map) continue;
        final String type = (part['type'] ?? '').toString();
        if (type == 'text') {
          text = text.isEmpty
              ? (part['text'] ?? '').toString()
              : '$text\n${part['text'] ?? ''}';
        } else if (type == 'image_url') {
          final ChatImage? img = ChatImage.fromUrl(part['image_url']);
          if (img != null) images.add(img);
        }
      }
    } else {
      text = (rawContent ?? '').toString();
    }
    return ChatMessage(
      (json['role'] ?? 'user').toString(),
      text,
      toolCalls: calls,
      toolCallId: rawId == null ? null : rawId.toString(),
      images: images,
    );
  }

  Map<String, dynamic> toJson() {
    final Map<String, dynamic> m = <String, dynamic>{
      'role': role,
      'content': content,
    };
    // 带图的消息用内容块数组：先文字，再图片。纯文本消息保持原样，
    // 免得给所有上游都换一套结构。
    if (images.isNotEmpty && role == 'user') {
      final List<Map<String, dynamic>> parts = <Map<String, dynamic>>[];
      if (content.trim().isNotEmpty) {
        parts.add(<String, dynamic>{'type': 'text', 'text': content});
      }
      for (final ChatImage img in images) {
        parts.add(<String, dynamic>{
          'type': 'image_url',
          'image_url': <String, dynamic>{'url': img.dataUrl},
        });
      }
      m['content'] = parts;
    }
    if (toolCalls != null && toolCalls!.isNotEmpty) {
      m['tool_calls'] = toolCalls!
          .map((ToolCall t) => <String, dynamic>{
                'id': t.id,
                'type': 'function',
                'function': <String, dynamic>{
                  'name': t.name,
                  'arguments': jsonEncode(t.arguments),
                },
              })
          .toList();
    }
    if (toolCallId != null) m['tool_call_id'] = toolCallId;
    return m;
  }
}

/// 模型返回的一条工具调用请求。
class ToolCall {
  final String id;
  final String name;
  final Map<String, dynamic> arguments;

  /// 上游返回的 arguments 原始文本（流式拼装后的完整串）。
  final String rawArguments;

  /// 原始文本非空却不是合法 JSON 对象。
  ///
  /// 绝大多数情况是单次输出被 max_tokens 截断：JSON 在中途断掉，参数全丢。
  /// 旧实现把它静默当成 `{}` 去执行，于是出现"模型老是忘记写 path"的假象。
  final bool argumentsBroken;

  const ToolCall(this.id, this.name, this.arguments,
      {this.rawArguments = '', this.argumentsBroken = false});

  factory ToolCall.fromJson(Map<dynamic, dynamic> json) {
    final Map<dynamic, dynamic> fn = (json['function'] is Map)
        ? json['function'] as Map<dynamic, dynamic>
        : <dynamic, dynamic>{};
    Map<String, dynamic> args = <String, dynamic>{};
    bool broken = false;
    String rawText = '';
    final Object? raw = fn['arguments'];
    if (raw is String && raw.isNotEmpty) {
      rawText = raw;
      try {
        final Object? decoded = jsonDecode(raw);
        if (decoded is Map) {
          args = Map<String, dynamic>.from(decoded);
        } else {
          broken = true;
        }
      } catch (_) {
        broken = true;
      }
    } else if (raw is Map) {
      args = Map<String, dynamic>.from(raw);
    }
    return ToolCall(
      (json['id'] as String?) ?? '',
      (fn['name'] as String?) ?? '',
      args,
      rawArguments: rawText,
      argumentsBroken: broken,
    );
  }
}

/// 一次带工具的补全结果。
/// 一次（或累计）模型调用的 token 用量。
///
/// 用途：让界面把"这轮花了多少"摆出来——用户看不到用量时，一旦上下文被
/// 压缩、表现变差，会误以为模型"降智"。
class TokenUsage {
  const TokenUsage({
    this.prompt = 0,
    this.completion = 0,
    this.total = 0,
  });

  static const TokenUsage zero = TokenUsage();

  final int prompt;
  final int completion;
  final int total;

  bool get isEmpty => prompt == 0 && completion == 0 && total == 0;

  TokenUsage operator +(TokenUsage other) => TokenUsage(
        prompt: prompt + other.prompt,
        completion: completion + other.completion,
        total: (total == 0 && other.total == 0)
            ? prompt + other.prompt + completion + other.completion
            : total + other.total,
      );

  Map<String, dynamic> toJson() => <String, dynamic>{
        'prompt': prompt,
        'completion': completion,
        'total': total,
      };

  /// 人类可读：1.2k / 340。
  String get label {
    String fmt(int n) {
      if (n >= 1000000) return '${(n / 1000000).toStringAsFixed(1)}m';
      if (n >= 1000) return '${(n / 1000).toStringAsFixed(1)}k';
      return '$n';
    }

    return '↑${fmt(prompt)} ↓${fmt(completion)}';
  }

  /// 从兼容接口的 usage 字段解析（字段名各家略有差异）。
  static TokenUsage? fromJson(Object? raw) {
    if (raw is! Map) return null;
    int pick(List<String> keys) {
      for (final String k in keys) {
        final Object? v = raw[k];
        if (v is num) return v.toInt();
        if (v is String) {
          final int? parsed = int.tryParse(v);
          if (parsed != null) return parsed;
        }
      }
      return 0;
    }

    final int prompt =
        pick(<String>['prompt_tokens', 'input_tokens', 'promptTokens']);
    final int completion = pick(
        <String>['completion_tokens', 'output_tokens', 'completionTokens']);
    final int total =
        pick(<String>['total_tokens', 'totalTokens']) == 0
            ? prompt + completion
            : pick(<String>['total_tokens', 'totalTokens']);
    if (prompt == 0 && completion == 0 && total == 0) return null;
    return TokenUsage(prompt: prompt, completion: completion, total: total);
  }
}

class CompletionResult {
  final String text;
  final List<ToolCall> toolCalls;

  /// 本次调用的 token 用量（上游未返回时为空）。
  final TokenUsage? usage;

  /// 模型返回的思考内容（reasoning_content / reasoning，若服务端提供）。
  final String reasoning;

  /// 上游的结束原因：stop / length / tool_calls / content_filter …
  ///
  /// `length` 表示被输出上限截断：正文会断在半句，工具参数 JSON 会断在半截。
  final String finishReason;

  const CompletionResult(this.text, this.toolCalls,
      {this.reasoning = '', this.usage, this.finishReason = 'stop'});

  bool get truncated => finishReason == 'length';

  bool get hasTools => toolCalls.isNotEmpty;
}

/// 上游是不是在拒绝请求参数（400/422 且提到思考相关字段）。
bool _looksLikeParamRejection(ModelCallException e) {
  final int? code = e.statusCode;
  if (code != 400 && code != 422) return false;
  final String msg = e.toString().toLowerCase();
  const List<String> marks = <String>[
    'reasoning_effort',
    'reasoning effort',
    'thinking_budget',
    'thinking budget',
    'thinking',
    'unsupported parameter',
    'invalid parameter',
    'unknown field',
  ];
  return marks.any(msg.contains);
}

/// 是否思考型模型（自带长链推理，输出里 reasoning 与答案共享 token 预算）。
///
/// 这类模型对 `temperature` 的容忍度很低：有的网关收到非默认温度会静默关掉思考，
/// 有的直接 400。识别出来就干脆不发该字段，交给上游默认值。
bool isReasoningModel(String modelId) {
  final String id = modelId.toLowerCase();
  const List<String> marks = <String>[
    'r1',
    'qwq',
    'reasoner',
    'reasoning',
    'thinking',
    '-o1',
    '-o3',
    '-o4',
    'o1-',
    'o3-',
    'o4-',
    'qwq-',
    'z1',
    'glm-4.5',
    'glm-5',
  ];
  for (final String m in marks) {
    if (id.contains(m)) return true;
  }
  return false;
}

/// 组装请求体：思考模型不塞 temperature，其余保持用户配置。
Map<String, dynamic> _basePayload(
  ModelConfig cfg,
  List<ChatMessage> messages, {
  required bool stream,
  required int maxTokens,
}) {
  final Map<String, dynamic> payload = <String, dynamic>{
    'model': cfg.modelId,
    'messages': messages.map((ChatMessage m) => m.toJson()).toList(),
    'max_tokens': maxTokens,
    'stream': stream,
  };
  // 用户显式选了思考强度，就更不该再拿 temperature 去干扰采样。
  final bool thinkingConfigured = cfg.thinkingLevel != 'default';
  if (!isReasoningModel(cfg.modelId) && !thinkingConfigured) {
    payload['temperature'] = cfg.temperature;
  }
  _applyThinkingOptions(payload, cfg);
  return payload;
}

void _applyThinkingOptions(Map<String, dynamic> payload, ModelConfig cfg) {
  if (cfg.thinkingLevel != 'default') {
    payload['reasoning_effort'] =
        cfg.thinkingLevel == 'off' ? 'none' : cfg.thinkingLevel;
  }
  if (cfg.thinkingBudget > 0) {
    payload['thinking_budget'] = cfg.thinkingBudget;
  }
}

String _extractReasoning(Map<dynamic, dynamic> msg) {
  final Object? r = msg['reasoning_content'] ?? msg['reasoning'];
  if (r == null) return '';
  if (r is String) return r;
  if (r is List) {
    final StringBuffer sb = StringBuffer();
    for (final Object? part in r) {
      if (part is Map && part['text'] != null)
        sb.write(part['text']);
      else if (part is String) sb.write(part);
    }
    return sb.toString();
  }
  return r.toString();
}

/// 流式分片里的思考增量（兼容 reasoning_content / reasoning / 数组分段）。
String _deltaReasoning(Map<dynamic, dynamic> delta) {
  final Object? r = delta['reasoning_content'] ?? delta['reasoning'];
  if (r == null) return '';
  if (r is String) return r;
  if (r is Map) return (r['text'] ?? r['content'] ?? '').toString();
  if (r is List) {
    final StringBuffer sb = StringBuffer();
    for (final Object? part in r) {
      if (part is Map && part['text'] != null)
        sb.write(part['text']);
      else if (part is String) sb.write(part);
    }
    return sb.toString();
  }
  return r.toString();
}

/// 主动探测思考档位的结果。
class EffortProbeResult {
  final List<String> efforts;

  /// ok：试出来了；ignored：上游忽略该参数；none：全被拒；error：没探成。
  final String verdict;
  final String note;
  const EffortProbeResult({
    required this.efforts,
    required this.verdict,
    required this.note,
  });

  Map<String, dynamic> toJson() => <String, dynamic>{
        'reasoning_efforts': efforts,
        'verdict': verdict,
        'note': note,
      };
}

/// 流式 tool_calls 的分段累积器。
class _ToolCallDraft {
  String id = '';
  String name = '';
  final StringBuffer arguments = StringBuffer();
}

class StreamChunk {
  final String delta;
  final bool done;
  const StreamChunk(this.delta, this.done);
}

/// 上游模型及其声明的能力（当前主要是思考档位）。
class RemoteModelInfo {
  final String id;
  final List<String> reasoningEfforts;
  final Map<String, dynamic> raw;
  const RemoteModelInfo({
    required this.id,
    this.reasoningEfforts = const <String>[],
    this.raw = const <String, dynamic>{},
  });

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'reasoning_efforts': reasoningEfforts,
      };
}

List<String> extractReasoningEfforts(Object? node) {
  const Set<String> keys = <String>{
    'supported_reasoning_efforts',
    'reasoning_efforts',
    'allowed_reasoning_efforts',
    'available_reasoning_efforts',
    'thinking_levels',
    'supported_thinking_levels',
    'effort_levels',
  };
  final Set<String> out = <String>{};
  void walk(Object? v, String? key) {
    if (v is Map) {
      v.forEach((Object? k, Object? val) {
        final String ks = k.toString();
        if (keys.contains(ks)) {
          if (val is List) {
            for (final Object? e in val) {
              if (e is String && e.trim().isNotEmpty) out.add(e.trim());
              if (e is Map) {
                final Object? id =
                    e['id'] ?? e['value'] ?? e['name'] ?? e['level'];
                if (id != null && id.toString().trim().isNotEmpty) {
                  out.add(id.toString().trim());
                }
              }
            }
          } else if (val is String && val.trim().isNotEmpty) {
            out.addAll(val
                .split(RegExp(r'[,，\s]+'))
                .where((String s) => s.isNotEmpty));
          }
        }
        walk(val, ks);
      });
    } else if (v is List) {
      for (final Object? e in v) {
        walk(e, key);
      }
    }
  }

  walk(node, null);
  return out.toList(growable: false);
}


/// 解析响应体：正常是 JSON；有些网关即使 `stream:false` 也回 SSE，
/// 这里把 `data:` 分片拼回一个 OpenAI 风格的对象，避免直接 JSON 解析失败。
Map<String, dynamic> decodeResponseBody(String body) {
  final String t = body.trim();
  if (t.startsWith('{') || t.startsWith('[')) {
    final Object? v = jsonDecode(t);
    if (v is Map<String, dynamic>) return v;
    if (v is Map) return Map<String, dynamic>.from(v);
    throw ModelCallException('响应不是 JSON 对象');
  }
  final StringBuffer content = StringBuffer();
  final StringBuffer reasoning = StringBuffer();
  final Map<int, Map<String, dynamic>> toolCalls = <int, Map<String, dynamic>>{};
  Object? usage;
  String finish = '';
  for (final String raw in t.split('\n')) {
    final String line = raw.trim();
    if (!line.startsWith('data:')) continue;
    final String payload = line.substring(5).trim();
    if (payload.isEmpty || payload == '[DONE]') continue;
    Object? parsed;
    try {
      parsed = jsonDecode(payload);
    } catch (_) {
      continue;
    }
    if (parsed is! Map) continue;
    if (parsed['usage'] != null) usage = parsed['usage'];
    final Object? choices = parsed['choices'];
    if (choices is! List || choices.isEmpty) continue;
    final Object? first = choices.first;
    if (first is! Map) continue;
    if (first['finish_reason'] != null) finish = first['finish_reason'].toString();
    final Object? delta = first['delta'] ?? first['message'];
    if (delta is! Map) continue;
    final Object? c = delta['content'];
    if (c is String && c.isNotEmpty) content.write(c);
    final Object? r = delta['reasoning_content'] ?? delta['reasoning'];
    if (r is String && r.isNotEmpty) reasoning.write(r);
    final Object? tc = delta['tool_calls'];
    if (tc is List) {
      for (final Object? item in tc) {
        if (item is! Map) continue;
        final int idx = (item['index'] is num) ? (item['index'] as num).toInt() : toolCalls.length;
        final Map<String, dynamic> acc =
            toolCalls.putIfAbsent(idx, () => <String, dynamic>{'index': idx});
        final Object? id = item['id'];
        if (id is String && id.isNotEmpty) acc['id'] = id;
        final Object? type = item['type'];
        if (type is String && type.isNotEmpty) acc['type'] = type;
        final Object? fn = item['function'];
        if (fn is Map) {
          final Map<String, dynamic> f =
              (acc['function'] as Map<String, dynamic>?) ?? <String, dynamic>{};
          final Object? name = fn['name'];
          if (name is String && name.isNotEmpty) f['name'] = name;
          final Object? args = fn['arguments'];
          if (args is String) f['arguments'] = '${f['arguments'] ?? ''}$args';
          acc['function'] = f;
        }
      }
    }
  }
  return <String, dynamic>{
    'choices': <dynamic>[
      <String, dynamic>{
        'finish_reason': finish.isEmpty ? 'stop' : finish,
        'message': <String, dynamic>{
          'content': content.toString(),
          if (reasoning.isNotEmpty) 'reasoning_content': reasoning.toString(),
          if (toolCalls.isNotEmpty)
            'tool_calls': (toolCalls.values.toList()
              ..sort((Map<String, dynamic> a, Map<String, dynamic> b) =>
                  (a['index'] as int).compareTo(b['index'] as int))),
        },
      }
    ],
    if (usage != null) 'usage': usage,
  };
}

class ModelClient {
  final SecretStore secrets;
  final Logger logger;

  ModelClient({required this.secrets, required this.logger});

  Uri _endpoint(ModelConfig cfg, String path) {
    final String base = cfg.baseUrl.endsWith('/')
        ? cfg.baseUrl.substring(0, cfg.baseUrl.length - 1)
        : cfg.baseUrl;
    return Uri.parse('$base$path');
  }

  Future<String> _apiKey(ModelConfig cfg) async {
    final String? key = await secrets.getDecrypted(cfg.apiKeyRef);
    if (key == null || key.isEmpty) {
      throw ModelCallException('API Key 未配置或无法解密（ref=${cfg.apiKeyRef}）');
    }
    return key;
  }

  Map<String, String> _headers(ModelConfig cfg, String key) => <String, String>{
        'Content-Type': 'application/json',
        'Authorization': 'Bearer $key',
      };

  HttpClient _client(ModelConfig cfg) {
    final HttpClient c = HttpClient();
    c.connectionTimeout = cfg.timeout;
    c.idleTimeout = cfg.timeout;
    return c;
  }

  bool _retryable(Object e) {
    if (e is ModelCallException) {
      if (e.cancelled) return false;
      final int? code = e.statusCode;
      if (code == null) return true; // 网络不可达 / 超时 / 解析前失败
      return code == 408 || code == 429 || code >= 500;
    }
    if (e is SocketException || e is TimeoutException) return true;
    if (e is HttpException) return true;
    return false;
  }

  /// 连接测试：请求 /models，成功即视为可用。
  Future<bool> testConnection(ModelConfig cfg) async {
    try {
      await fetchModels(cfg);
      return true;
    } on ModelCallException {
      return false;
    }
  }

  /// 获取模型列表。服务不支持时抛出 ModelCallException(404)。
  Future<List<String>> fetchModels(ModelConfig cfg,
      {CancelToken? cancel}) async {
    cancel?.throwIfCancelled();
    final String key = await _apiKey(cfg);
    final HttpClient client = _client(cfg);
    void onCancel() => client.close(force: true);
    cancel?.onCancel(onCancel);
    try {
      final HttpClientRequest req =
          await client.getUrl(_endpoint(cfg, '/models')).timeout(cfg.timeout);
      _headers(cfg, key).forEach(req.headers.set);
      final HttpClientResponse res = await req.close().timeout(cfg.timeout);
      final String body =
          await utf8.decoder.bind(res).join().timeout(cfg.timeout);
      if (res.statusCode != 200) {
        throw ModelCallException('GET /models 失败: HTTP ${res.statusCode}',
            statusCode: res.statusCode);
      }
      final Map<String, dynamic> json =
          decodeResponseBody(body);
      final List<dynamic> data =
          (json['data'] as List<dynamic>?) ?? <dynamic>[];
      return data
          .map((dynamic e) =>
              (e is Map && e['id'] is String) ? e['id'] as String : '')
          .where((String s) => s.isNotEmpty)
          .toList();
    } on SocketException catch (e) {
      if (cancel?.isCancelled ?? false) throw ModelCallException.cancelled();
      throw ModelCallException('网络不可达: ${e.message}');
    } on TimeoutException {
      if (cancel?.isCancelled ?? false) throw ModelCallException.cancelled();
      throw ModelCallException('连接超时');
    } catch (e) {
      if (cancel?.isCancelled ?? false) throw ModelCallException.cancelled();
      if (e is ModelCallException) rethrow;
      throw ModelCallException('请求失败: $e');
    } finally {
      cancel?.removeOnCancel(onCancel);
      client.close();
    }
  }

  /// 获取模型列表及上游在模型对象中声明的思考档位。
  Future<List<RemoteModelInfo>> fetchModelCapabilities(ModelConfig cfg,
      {CancelToken? cancel}) async {
    cancel?.throwIfCancelled();
    final String key = await _apiKey(cfg);
    final HttpClient client = _client(cfg);
    void onCancel() => client.close(force: true);
    cancel?.onCancel(onCancel);
    try {
      final HttpClientRequest req =
          await client.getUrl(_endpoint(cfg, '/models')).timeout(cfg.timeout);
      _headers(cfg, key).forEach(req.headers.set);
      final HttpClientResponse res = await req.close().timeout(cfg.timeout);
      final String body =
          await utf8.decoder.bind(res).join().timeout(cfg.timeout);
      if (res.statusCode != 200) {
        throw ModelCallException('GET /models 失败: HTTP ${res.statusCode}',
            statusCode: res.statusCode);
      }
      final Map<String, dynamic> json =
          decodeResponseBody(body);
      final List<dynamic> data =
          (json['data'] as List<dynamic>?) ?? <dynamic>[];
      return data
          .whereType<Map>()
          .map((Map raw) {
            final String id = (raw['id'] ?? raw['model'] ?? '').toString();
            return RemoteModelInfo(
              id: id,
              reasoningEfforts: extractReasoningEfforts(raw),
              raw: Map<String, dynamic>.from(raw),
            );
          })
          .where((RemoteModelInfo m) => m.id.isNotEmpty)
          .toList();
    } finally {
      cancel?.removeOnCancel(onCancel);
      client.close();
    }
  }

  /// 上游常见档位（DeepSeek / OpenAI 系）。
  static const List<String> kEffortCandidates = <String>[
    'minimal',
    'low',
    'medium',
    'high',
    'xhigh',
  ];

  /// 主动探测上游接受哪些思考档位。
  ///
  /// 为什么需要：很多代理的 `GET /models` 只回 id，不声明能力；这时只能拿
  /// 一个明显非法的档位做对照——
  /// - 非法档位被拒（400/422）说明上游真的校验枚举，可以逐个试；
  /// - 非法档位也被接受，说明上游**忽略**这个参数，探出来也没意义，直接说明。
  Future<EffortProbeResult> probeReasoningEfforts(
    ModelConfig cfg, {
    List<String> candidates = kEffortCandidates,
    CancelToken? cancel,
  }) async {
    final String key = await _apiKey(cfg);
    Future<int> ping(String effort) async {
      final HttpClient client = _client(cfg);
      try {
        final HttpClientRequest req = await client
            .postUrl(_endpoint(cfg, '/chat/completions'))
            .timeout(cfg.timeout);
        _headers(cfg, key).forEach(req.headers.set);
        req.headers.contentType = ContentType.json;
        req.write(jsonEncode(<String, dynamic>{
          'model': cfg.modelId,
          'messages': <Map<String, dynamic>>[
            <String, dynamic>{'role': 'user', 'content': 'ping'},
          ],
          'max_tokens': 16,
          'stream': false,
          'reasoning_effort': effort,
        }));
        final HttpClientResponse res = await req.close().timeout(cfg.timeout);
        await utf8.decoder.bind(res).join().timeout(cfg.timeout);
        return res.statusCode;
      } finally {
        client.close(force: true);
      }
    }

    try {
      // 并发发：一次问清，串行要十几秒，用户会以为卡死。
      final List<String> all = <String>['__forgeai_invalid_effort__', ...candidates];
      final List<int> codes = await Future.wait<int>(all.map(ping));
      final int control = codes.first;
      if (control == 200) {
        return const EffortProbeResult(
          efforts: <String>[],
          verdict: 'ignored',
          note: '上游不校验 reasoning_effort（连非法值都接受），说明这个参数被忽略，'
              '试出来的档位没有实际作用。',
        );
      }
      if (control != 400 && control != 422) {
        return EffortProbeResult(
          efforts: const <String>[],
          verdict: 'error',
          note: '对照组返回 HTTP $control，无法判断是否支持档位（可能需要重试或换 Key）。',
        );
      }
      final List<String> ok = <String>[];
      int? badCode;
      for (int i = 0; i < candidates.length; i++) {
        final int code = codes[i + 1];
        if (code == 200) {
          ok.add(candidates[i]);
        } else if (code != 400 && code != 422) {
          badCode = code;
        }
      }
      if (badCode != null && ok.isEmpty) {
        return EffortProbeResult(
          efforts: const <String>[],
          verdict: 'error',
          note: '探测过程中出现 HTTP $badCode，结果不可信。',
        );
      }
      return EffortProbeResult(
        efforts: ok,
        verdict: ok.isEmpty ? 'none' : 'ok',
        note: ok.isEmpty
            ? '上游校验参数，但所有候选档位都被拒（这个模型可能不接受 reasoning_effort）。'
            : '上游校验参数，实测接受：${ok.join(' / ')}。',
      );
    } catch (e) {
      return EffortProbeResult(
        efforts: const <String>[],
        verdict: 'error',
        note: '探测失败：$e',
      );
    }
  }

  /// 单次补全（默认非流式），带重试与取消。
  ///
  /// 传入 [onDelta] 时改用流式接口，逐块回调增量文本（用于实时展示）。
  Future<String> complete(ModelConfig cfg, String prompt,
      {List<ChatMessage>? history,
      String? systemPrompt,
      CancelToken? cancel,
      void Function(String delta)? onDelta}) async {
    final List<ChatMessage> messages = <ChatMessage>[
      if (systemPrompt != null && systemPrompt.isNotEmpty)
        ChatMessage('system', systemPrompt),
      ...?history,
      // prompt 为空时（历史已以 user 消息结尾，如文本协议多轮回灌）不追加空消息。
      if (prompt.isNotEmpty) ChatMessage('user', prompt),
    ];
    if (onDelta != null) {
      return _completeStreaming(cfg, messages,
          cancel: cancel, onDelta: onDelta);
    }
    return _withRetry<String>(cfg, cancel, () async {
      return _completeOnce(cfg, messages, cancel: cancel);
    });
  }

  Future<T> _withRetry<T>(
    ModelConfig cfg,
    CancelToken? cancel,
    Future<T> Function() action,
  ) async {
    int attempt = 0;
    Object? lastError;
    while (attempt <= cfg.maxRetries) {
      cancel?.throwIfCancelled();
      try {
        return await action();
      } catch (e) {
        lastError = e;
        if (cancel?.isCancelled ?? false) throw ModelCallException.cancelled();
        if (!_retryable(e)) {
          if (e is ModelCallException) rethrow;
          throw ModelCallException('请求失败: $e');
        }
        attempt += 1;
        if (attempt > cfg.maxRetries) break;
        logger.warn('model',
            'request failed (attempt $attempt/${cfg.maxRetries}): ${Logger.redact(e.toString())}');
      }
    }
    throw ModelCallException('补全失败（重试 ${cfg.maxRetries} 次）: $lastError');
  }

  /// 带工具定义的补全（OpenAI function calling）。
  ///
  /// [tools] 为 OpenAI tools 数组；[history] 可包含 assistant(tool_calls) 与
  /// role=tool 的结果消息，用于多轮回路。返回文本与模型请求的工具调用列表。
  Future<CompletionResult> completeWithTools(
    ModelConfig cfg,
    String prompt, {
    List<ChatMessage>? history,
    String? systemPrompt,
    List<Map<String, dynamic>>? tools,
    CancelToken? cancel,
  }) async {
    final List<ChatMessage> messages = <ChatMessage>[
      if (systemPrompt != null && systemPrompt.isNotEmpty)
        ChatMessage('system', systemPrompt),
      ...?history,
      // 工具回路续跑时 prompt 为空：此时历史已以 tool 结果结尾，不能再追加空 user 消息。
      if (prompt.isNotEmpty) ChatMessage('user', prompt),
    ];
    return _withRetry<CompletionResult>(cfg, cancel, () async {
      return _completeWithToolsOnce(cfg, messages, tools, cancel: cancel);
    });
  }

  /// 带工具定义的流式补全：思考与正文逐块回调，tool_calls 增量按 index 拼接
  /// 后统一返回。界面因此能在子 Agent 执行过程中看到逐字思考与输出。
  ///
  /// 已回调过增量后不再重试，避免重复文本。
  Future<CompletionResult> completeWithToolsStreaming(
    ModelConfig cfgSource,
    String prompt, {
    List<ChatMessage>? history,
    String? systemPrompt,
    List<Map<String, dynamic>>? tools,
    CancelToken? cancel,
    void Function(String delta)? onContent,
    void Function(String delta)? onReasoning,
  }) async {
    ModelConfig cfg = cfgSource;
    final List<ChatMessage> messages = <ChatMessage>[
      if (systemPrompt != null && systemPrompt.isNotEmpty)
        ChatMessage('system', systemPrompt),
      ...?history,
      if (prompt.isNotEmpty) ChatMessage('user', prompt),
    ];
    int attempt = 0;
    Object? lastError;
    bool emitted = false;
    // 上游对 reasoning_effort / thinking_budget 这类字段可能直接 400。此时先剥掉
    // 思考参数用一个"干净"请求重试，别把整轮降级成文本协议（那才是真的变笨）。
    bool strippedThinking = false;
    while (attempt <= cfg.maxRetries) {
      cancel?.throwIfCancelled();
      try {
        return await _streamToolsOnce(
          cfg,
          messages,
          tools,
          cancel: cancel,
          onContent: (String d) {
            emitted = true;
            onContent?.call(d);
          },
          onReasoning: (String d) {
            emitted = true;
            onReasoning?.call(d);
          },
        );
      } catch (e) {
        lastError = e;
        if (!strippedThinking &&
            !emitted &&
            e is ModelCallException &&
            _looksLikeParamRejection(e)) {
          strippedThinking = true;
          cfg = cfg.copyWith(thinkingLevel: 'default', thinkingBudget: 0);
          logger.warn('model',
              '上游拒绝了思考参数，剥离 reasoning_effort/thinking_budget 重试一次');
          continue;
        }
        if (emitted || cancel?.isCancelled == true || !_retryable(e)) {
          if (cancel?.isCancelled ?? false)
            throw ModelCallException.cancelled();
          if (e is ModelCallException) rethrow;
          throw ModelCallException('流式请求失败: $e');
        }
        attempt += 1;
        if (attempt > cfg.maxRetries) break;
        logger.warn('model',
            'stream tools failed (attempt $attempt/${cfg.maxRetries}): ${Logger.redact(e.toString())}');
      }
    }
    throw ModelCallException('补全失败（重试 ${cfg.maxRetries} 次）: $lastError');
  }

  Future<CompletionResult> _streamToolsOnce(
    ModelConfig cfg,
    List<ChatMessage> messages,
    List<Map<String, dynamic>>? tools, {
    CancelToken? cancel,
    required void Function(String delta) onContent,
    required void Function(String delta) onReasoning,
  }) async {
    cancel?.throwIfCancelled();
    final String key = await _apiKey(cfg);
    final HttpClient client = _client(cfg);
    HttpClientRequest? req;
    void onCancel() {
      try {
        req?.abort(ModelCallException.cancelled());
      } catch (_) {}
      client.close(force: true);
    }

    cancel?.onCancel(onCancel);
    try {
      req = await client
          .postUrl(_endpoint(cfg, '/chat/completions'))
          .timeout(cfg.timeout);
      _headers(cfg, key).forEach(req.headers.set);
      final Map<String, dynamic> payload = _basePayload(cfg, messages,
          stream: true, maxTokens: cfg.maxTokens);
      if (tools != null && tools.isNotEmpty) payload['tools'] = tools;
      req.add(utf8.encode(jsonEncode(payload)));
      final HttpClientResponse res = await req.close().timeout(cfg.timeout);
      if (res.statusCode != 200) {
        final String body =
            await utf8.decoder.bind(res).join().timeout(cfg.timeout);
        throw ModelCallException(
            'HTTP ${res.statusCode}: ${_safeSnippet(body)}',
            statusCode: res.statusCode);
      }
      // 少数网关/反代不理会 stream:true，直接回整包 JSON：此时按非流式解析，
      // 一次性回调全文，避免整轮变空。
      final String mime = res.headers.contentType?.mimeType ?? '';
      if (!mime.contains('event-stream')) {
        final String body =
            await utf8.decoder.bind(res).join().timeout(cfg.timeout);
        final Map<String, dynamic> json =
            decodeResponseBody(body);
        final List<dynamic> choices =
            (json['choices'] as List<dynamic>?) ?? <dynamic>[];
        if (choices.isEmpty) throw ModelCallException('响应无 choices');
        final Object? firstChoice = choices.first;
        final Map<dynamic, dynamic> msg =
            (firstChoice is Map && firstChoice['message'] is Map)
                ? firstChoice['message'] as Map
                : <dynamic, dynamic>{};
        final String text = (msg['content']?.toString()) ?? '';
        final String reason = _extractReasoning(msg);
        if (reason.isNotEmpty) onReasoning(reason);
        if (text.isNotEmpty) onContent(text);
        final List<ToolCall> calls = <ToolCall>[];
        final Object? rawCalls = msg['tool_calls'];
        if (rawCalls is List) {
          for (final Object? c in rawCalls) {
            if (c is Map) calls.add(ToolCall.fromJson(c));
          }
        }
        final String wholeFinish = (firstChoice is Map &&
                firstChoice['finish_reason'] != null)
            ? firstChoice['finish_reason'].toString()
            : 'stop';
        return CompletionResult(text, calls,
            reasoning: reason,
            usage: TokenUsage.fromJson(json['usage']),
            finishReason: wholeFinish);
      }
      final StringBuffer content = StringBuffer();
      final StringBuffer reasoning = StringBuffer();
      final Map<int, _ToolCallDraft> drafts = <int, _ToolCallDraft>{};
      TokenUsage? usage;
      String finish = '';
      final Stream<String> lines = utf8.decoder
          .bind(res)
          .transform(const LineSplitter())
          .timeout(cfg.timeout);
      await for (final String line in lines) {
        cancel?.throwIfCancelled();
        if (!line.startsWith('data:')) continue;
        final String data = line.substring(5).trim();
        if (data == '[DONE]') break;
        Map<String, dynamic> json;
        try {
          json = jsonDecode(data) as Map<String, dynamic>;
        } catch (_) {
          continue;
        }
        // 有些上游把 usage 放在最后一个只带 usage 的块里，先收下。
        final TokenUsage? chunkUsage = TokenUsage.fromJson(json['usage']);
        if (chunkUsage != null) usage = chunkUsage;
        final List<dynamic> choices =
            (json['choices'] as List<dynamic>?) ?? <dynamic>[];
        if (choices.isEmpty) continue;
        final Object? first = choices.first;
        if (first is! Map) continue;
        final Object? rawFinish = first['finish_reason'];
        if (rawFinish != null && rawFinish.toString().isNotEmpty) {
          finish = rawFinish.toString();
        }
        final Object? rawDelta = first['delta'] ?? first['message'];
        if (rawDelta is! Map) continue;
        final String reasonDelta = _deltaReasoning(rawDelta);
        if (reasonDelta.isNotEmpty) {
          reasoning.write(reasonDelta);
          onReasoning(reasonDelta);
        }
        final Object? piece = rawDelta['content'];
        if (piece != null) {
          final String text = piece is String ? piece : piece.toString();
          if (text.isNotEmpty) {
            content.write(text);
            onContent(text);
          }
        }
        final Object? rawCalls = rawDelta['tool_calls'];
        if (rawCalls is List) {
          for (final Object? item in rawCalls) {
            if (item is! Map) continue;
            final int index = (item['index'] as num?)?.toInt() ?? drafts.length;
            final _ToolCallDraft draft =
                drafts.putIfAbsent(index, () => _ToolCallDraft());
            final String? id = item['id']?.toString();
            if (id != null && id.isNotEmpty) draft.id = id;
            final Object? fn = item['function'];
            if (fn is Map) {
              final String? name = fn['name']?.toString();
              if (name != null && name.isNotEmpty) draft.name = name;
              final Object? args = fn['arguments'];
              if (args is String) draft.arguments.write(args);
            } else if (item['name'] != null) {
              draft.name = item['name'].toString();
              final Object? args = item['arguments'];
              if (args is String) draft.arguments.write(args);
            }
          }
        }
      }
      final List<ToolCall> calls = <ToolCall>[];
      final List<int> order = drafts.keys.toList()..sort();
      final int nowMs = DateTime.now().millisecondsSinceEpoch;
      for (int n = 0; n < order.length; n++) {
        final _ToolCallDraft d = drafts[order[n]]!;
        if (d.name.isEmpty) continue;
        Map<String, dynamic> args = <String, dynamic>{};
        bool broken = false;
        final String raw = d.arguments.toString().trim();
        if (raw.isNotEmpty) {
          try {
            final Object? decoded = jsonDecode(raw);
            if (decoded is Map) {
              args = Map<String, dynamic>.from(decoded);
            } else {
              broken = true;
            }
          } catch (_) {
            // 参数不是合法 JSON：多半是被输出上限截断，交给工具层明确报错，
            // 而不是悄悄按空参数执行（那才会出现"忘记写 path"）。
            broken = true;
          }
        }
        calls.add(ToolCall(
          d.id.isEmpty ? 'call_${nowMs}_$n' : d.id,
          d.name,
          args,
          rawArguments: raw,
          argumentsBroken: broken,
        ));
      }
      return CompletionResult(content.toString(), calls,
          reasoning: reasoning.toString(),
          usage: usage,
          finishReason: finish.isEmpty ? 'stop' : finish);
    } catch (e) {
      if (cancel?.isCancelled ?? false) throw ModelCallException.cancelled();
      if (e is ModelCallException) rethrow;
      if (e is SocketException) throw ModelCallException('网络不可达: ${e.message}');
      if (e is TimeoutException) throw ModelCallException('流式请求超时');
      throw ModelCallException('流式请求失败: $e');
    } finally {
      cancel?.removeOnCancel(onCancel);
      client.close();
    }
  }

  Future<CompletionResult> _completeWithToolsOnce(
    ModelConfig cfg,
    List<ChatMessage> messages,
    List<Map<String, dynamic>>? tools, {
    CancelToken? cancel,
  }) async {
    cancel?.throwIfCancelled();
    final String key = await _apiKey(cfg);
    final HttpClient client = _client(cfg);
    HttpClientRequest? req;
    void onCancel() {
      try {
        req?.abort(ModelCallException.cancelled());
      } catch (_) {}
      client.close(force: true);
    }

    cancel?.onCancel(onCancel);
    try {
      req = await client
          .postUrl(_endpoint(cfg, '/chat/completions'))
          .timeout(cfg.timeout);
      _headers(cfg, key).forEach(req.headers.set);
      final Map<String, dynamic> payload = _basePayload(cfg, messages,
          stream: false, maxTokens: cfg.maxTokens);
      if (tools != null && tools.isNotEmpty) payload['tools'] = tools;
      req.add(utf8.encode(jsonEncode(payload)));
      final HttpClientResponse res = await req.close().timeout(cfg.timeout);
      final String body =
          await utf8.decoder.bind(res).join().timeout(cfg.timeout);
      if (res.statusCode != 200) {
        throw ModelCallException(
            'HTTP ${res.statusCode}: ${_safeSnippet(body)}',
            statusCode: res.statusCode);
      }
      final Map<String, dynamic> json =
          decodeResponseBody(body);
      final List<dynamic> choices =
          (json['choices'] as List<dynamic>?) ?? <dynamic>[];
      if (choices.isEmpty) throw ModelCallException('响应无 choices');
      final Map<String, dynamic> first = choices.first as Map<String, dynamic>;
      final String finish = (first['finish_reason'] ?? 'stop').toString();
      final Map<dynamic, dynamic> msg = (first['message'] is Map)
          ? first['message'] as Map
          : <dynamic, dynamic>{};
      final String text = (msg['content']?.toString()) ?? '';
      final String reasoning = _extractReasoning(msg);
      final List<ToolCall> calls = <ToolCall>[];
      final Object? rawCalls = msg['tool_calls'];
      if (rawCalls is List) {
        for (final Object? c in rawCalls) {
          if (c is Map) calls.add(ToolCall.fromJson(c));
        }
      }
      return CompletionResult(text, calls,
          reasoning: reasoning,
          usage: TokenUsage.fromJson(json['usage']),
          finishReason: finish);
    } catch (e) {
      if (cancel?.isCancelled ?? false) throw ModelCallException.cancelled();
      if (e is ModelCallException) rethrow;
      if (e is SocketException) throw ModelCallException('网络不可达: ${e.message}');
      if (e is TimeoutException) throw ModelCallException('请求超时');
      throw ModelCallException('请求失败: $e');
    } finally {
      cancel?.removeOnCancel(onCancel);
      client.close();
    }
  }

  Future<String> _completeOnce(ModelConfig cfg, List<ChatMessage> messages,
      {CancelToken? cancel}) async {
    cancel?.throwIfCancelled();
    final String key = await _apiKey(cfg);
    final HttpClient client = _client(cfg);
    HttpClientRequest? req;
    void onCancel() {
      try {
        req?.abort(ModelCallException.cancelled());
      } catch (_) {}
      client.close(force: true);
    }

    cancel?.onCancel(onCancel);
    try {
      req = await client
          .postUrl(_endpoint(cfg, '/chat/completions'))
          .timeout(cfg.timeout);
      _headers(cfg, key).forEach(req.headers.set);
      final Map<String, dynamic> payload = _basePayload(cfg, messages,
          stream: false, maxTokens: cfg.maxTokens);
      // HttpClient 只接受 ASCII 字符串；非 ASCII（如中文 prompt）必须写 UTF-8 字节。
      req.add(utf8.encode(jsonEncode(payload)));
      final HttpClientResponse res = await req.close().timeout(cfg.timeout);
      final String body =
          await utf8.decoder.bind(res).join().timeout(cfg.timeout);
      if (res.statusCode != 200) {
        throw ModelCallException(
            'HTTP ${res.statusCode}: ${_safeSnippet(body)}',
            statusCode: res.statusCode);
      }
      final Map<String, dynamic> json =
          decodeResponseBody(body);
      final List<dynamic> choices =
          (json['choices'] as List<dynamic>?) ?? <dynamic>[];
      if (choices.isEmpty) throw ModelCallException('响应无 choices');
      final Map<String, dynamic> first = choices.first as Map<String, dynamic>;
      final Object? content = (first['message'] as Map?)?['content'];
      return content?.toString() ?? '';
    } catch (e) {
      if (cancel?.isCancelled ?? false) throw ModelCallException.cancelled();
      if (e is ModelCallException) rethrow;
      if (e is SocketException) throw ModelCallException('网络不可达: ${e.message}');
      if (e is TimeoutException) throw ModelCallException('请求超时');
      throw ModelCallException('请求失败: $e');
    } finally {
      cancel?.removeOnCancel(onCancel);
      client.close();
    }
  }

  /// 流式补全（内部用）：逐块回调增量文本，返回完整文本。失败按重试策略重试，
  /// 已输出过增量后不再重试（避免重复文本）。
  Future<String> _completeStreaming(
    ModelConfig cfg,
    List<ChatMessage> messages, {
    CancelToken? cancel,
    required void Function(String delta) onDelta,
  }) async {
    int attempt = 0;
    Object? lastError;
    bool emitted = false;
    while (attempt <= cfg.maxRetries) {
      cancel?.throwIfCancelled();
      final StringBuffer full = StringBuffer();
      try {
        await _streamInto(cfg, messages, cancel: cancel, onDelta: (String d) {
          emitted = true;
          full.write(d);
          onDelta(d);
        });
        return full.toString();
      } catch (e) {
        lastError = e;
        if (emitted || cancel?.isCancelled == true || !_retryable(e)) {
          if (e is ModelCallException) rethrow;
          throw ModelCallException('流式补全失败: $e');
        }
        attempt += 1;
        if (attempt > cfg.maxRetries) break;
        logger.warn('model',
            'stream failed (attempt $attempt/${cfg.maxRetries}): ${Logger.redact(e.toString())}');
      }
    }
    throw ModelCallException('流式补全失败（重试 ${cfg.maxRetries} 次）: $lastError');
  }

  Future<void> _streamInto(
    ModelConfig cfg,
    List<ChatMessage> messages, {
    CancelToken? cancel,
    required void Function(String delta) onDelta,
  }) async {
    final String key = await _apiKey(cfg);
    final HttpClient client = _client(cfg);
    HttpClientRequest? req;
    void onCancel() {
      try {
        req?.abort(ModelCallException.cancelled());
      } catch (_) {}
      client.close(force: true);
    }

    cancel?.onCancel(onCancel);
    try {
      req = await client
          .postUrl(_endpoint(cfg, '/chat/completions'))
          .timeout(cfg.timeout);
      _headers(cfg, key).forEach(req.headers.set);
      req.add(utf8.encode(jsonEncode(
          _basePayload(cfg, messages, stream: true, maxTokens: cfg.maxTokens))));
      final HttpClientResponse res = await req.close().timeout(cfg.timeout);
      if (res.statusCode != 200) {
        final String body =
            await utf8.decoder.bind(res).join().timeout(cfg.timeout);
        throw ModelCallException(
            'HTTP ${res.statusCode}: ${_safeSnippet(body)}',
            statusCode: res.statusCode);
      }
      final Stream<String> lines = utf8.decoder
          .bind(res)
          .transform(const LineSplitter())
          .timeout(cfg.timeout);
      await for (final String line in lines) {
        cancel?.throwIfCancelled();
        if (!line.startsWith('data:')) continue;
        final String data = line.substring(5).trim();
        if (data == '[DONE]') break;
        try {
          final Map<String, dynamic> json =
              jsonDecode(data) as Map<String, dynamic>;
          final List<dynamic> choices =
              (json['choices'] as List<dynamic>?) ?? <dynamic>[];
          if (choices.isEmpty) continue;
          final Object? choicesFirst = choices.first;
          if (choicesFirst is! Map) continue;
          final Object? delta = choicesFirst['delta'];
          if (delta is Map && delta['content'] != null) {
            onDelta(delta['content'].toString());
          }
        } catch (_) {
          // 忽略无法解析的 SSE 分片，避免单行错误中断整体流。
        }
      }
    } catch (e) {
      if (cancel?.isCancelled ?? false) throw ModelCallException.cancelled();
      if (e is ModelCallException) rethrow;
      if (e is SocketException) throw ModelCallException('网络不可达: ${e.message}');
      if (e is TimeoutException) throw ModelCallException('流式请求超时');
      throw ModelCallException('流式请求失败: $e');
    } finally {
      cancel?.removeOnCancel(onCancel);
      client.close();
    }
  }

  /// 流式输出。逐块返回 delta，结束时 done=true。支持取消与超时。
  Stream<StreamChunk> stream(ModelConfig cfg, String prompt,
      {List<ChatMessage>? history,
      String? systemPrompt,
      CancelToken? cancel}) async* {
    final List<ChatMessage> messages = <ChatMessage>[
      if (systemPrompt != null && systemPrompt.isNotEmpty)
        ChatMessage('system', systemPrompt),
      ...?history,
      ChatMessage('user', prompt),
    ];
    final StreamController<StreamChunk> controller =
        StreamController<StreamChunk>();
    void emit(String delta, bool done) {
      if (!controller.isClosed) controller.add(StreamChunk(delta, done));
    }

    _streamInto(cfg, messages,
            cancel: cancel, onDelta: (String d) => emit(d, false))
        .then((_) => emit('', true))
        .catchError((Object e) {
      if (!controller.isClosed) controller.addError(e);
    }).whenComplete(() {
      if (!controller.isClosed) controller.close();
    });
    yield* controller.stream;
  }

  /// 错误响应截断，且绝不回显 Authorization 等敏感头。
  String _safeSnippet(String body) {
    final String redacted = Logger.redact(body);
    return redacted.length > 200 ? '${redacted.substring(0, 200)}…' : redacted;
  }
}
