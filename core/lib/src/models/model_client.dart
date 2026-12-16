/// OpenAI 兼容接口客户端。
///
/// 支持：连接测试、流式输出、模型列表（服务支持时）、超时、重试、错误提示。
/// 默认只向用户配置的 Base URL 发送请求，不自动上传用户代码。
/// 使用 dart:io HttpClient，不绑定第三方网络库。

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'model_config.dart';
import '../security/secret_store.dart';
import '../tools/logger.dart';

class ModelCallException implements Exception {
  final String message;
  final int? statusCode;
  ModelCallException(this.message, {this.statusCode});
  @override
  String toString() => 'ModelCallException: $message';
}

class ChatMessage {
  final String role;
  final String content;

  /// assistant 消息携带的工具调用（function calling）。
  final List<ToolCall>? toolCalls;

  /// role=tool 时对应的工具调用 id，回灌结果用。
  final String? toolCallId;

  const ChatMessage(
    this.role,
    this.content, {
    this.toolCalls,
    this.toolCallId,
  });

  /// 工具结果消息。
  factory ChatMessage.toolResult(String callId, String content) =>
      ChatMessage('tool', content, toolCallId: callId);

  Map<String, dynamic> toJson() {
    final Map<String, dynamic> m = <String, dynamic>{
      'role': role,
      'content': content,
    };
    if (toolCalls != null && toolCalls!.isNotEmpty) {
      m['tool_calls'] = toolCalls!.map((ToolCall t) => <String, dynamic>{
            'id': t.id,
            'type': 'function',
            'function': <String, dynamic>{
              'name': t.name,
              'arguments': jsonEncode(t.arguments),
            },
          }).toList();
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

  const ToolCall(this.id, this.name, this.arguments);

  factory ToolCall.fromJson(Map<dynamic, dynamic> json) {
    final Map<dynamic, dynamic> fn = (json['function'] is Map)
        ? json['function'] as Map<dynamic, dynamic>
        : <dynamic, dynamic>{};
    Map<String, dynamic> args = <String, dynamic>{};
    final Object? raw = fn['arguments'];
    if (raw is String && raw.isNotEmpty) {
      try {
        final Object? decoded = jsonDecode(raw);
        if (decoded is Map) args = Map<String, dynamic>.from(decoded);
      } catch (_) {
        // 参数非法时保留空对象，由工具侧报错。
      }
    } else if (raw is Map) {
      args = Map<String, dynamic>.from(raw);
    }
    return ToolCall(
      (json['id'] as String?) ?? '',
      (fn['name'] as String?) ?? '',
      args,
    );
  }
}

/// 一次带工具的补全结果。
class CompletionResult {
  final String text;
  final List<ToolCall> toolCalls;

  const CompletionResult(this.text, this.toolCalls);

  bool get hasTools => toolCalls.isNotEmpty;
}

class StreamChunk {
  final String delta;
  final bool done;
  const StreamChunk(this.delta, this.done);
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

  Map<String, String> _headers(ModelConfig cfg, String key) =>
      <String, String>{
        'Content-Type': 'application/json',
        'Authorization': 'Bearer $key',
      };

  HttpClient _client(ModelConfig cfg) {
    final HttpClient c = HttpClient();
    c.connectionTimeout = cfg.timeout;
    c.idleTimeout = cfg.timeout;
    return c;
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
  Future<List<String>> fetchModels(ModelConfig cfg) async {
    final String key = await _apiKey(cfg);
    final HttpClient client = _client(cfg);
    try {
      final HttpClientRequest req =
          await client.getUrl(_endpoint(cfg, '/models')).timeout(cfg.timeout);
      _headers(cfg, key).forEach(req.headers.set);
      final HttpClientResponse res = await req.close().timeout(cfg.timeout);
      final String body = await utf8.decoder.bind(res).join();
      if (res.statusCode != 200) {
        throw ModelCallException('GET /models 失败: HTTP ${res.statusCode}',
            statusCode: res.statusCode);
      }
      final Map<String, dynamic> json =
          jsonDecode(body) as Map<String, dynamic>;
      final List<dynamic> data = (json['data'] as List<dynamic>?) ?? <dynamic>[];
      return data
          .map((dynamic e) => (e is Map && e['id'] is String) ? e['id'] as String : '')
          .where((String s) => s.isNotEmpty)
          .toList();
    } on SocketException catch (e) {
      throw ModelCallException('网络不可达: ${e.message}');
    } on TimeoutException {
      throw ModelCallException('连接超时');
    } finally {
      client.close();
    }
  }

  /// 单次补全（非流式），带重试。
  Future<String> complete(ModelConfig cfg, String prompt,
      {List<ChatMessage>? history, String? systemPrompt}) async {
    final List<ChatMessage> messages = <ChatMessage>[
      if (systemPrompt != null && systemPrompt.isNotEmpty)
        ChatMessage('system', systemPrompt),
      ...?history,
      ChatMessage('user', prompt),
    ];
    int attempt = 0;
    Object? lastError;
    while (attempt <= cfg.maxRetries) {
      try {
        return await _completeOnce(cfg, messages);
      } catch (e) {
        lastError = e;
        attempt += 1;
        if (attempt > cfg.maxRetries) break;
        logger.warn('model',
            'request failed (attempt $attempt/${cfg.maxRetries}): ${Logger.redact(e.toString())}');
      }
    }
    throw ModelCallException('补全失败（重试 ${cfg.maxRetries} 次）: ${lastError}');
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
  }) async {
    final List<ChatMessage> messages = <ChatMessage>[
      if (systemPrompt != null && systemPrompt.isNotEmpty)
        ChatMessage('system', systemPrompt),
      ...?history,
      ChatMessage('user', prompt),
    ];
    int attempt = 0;
    Object? lastError;
    while (attempt <= cfg.maxRetries) {
      try {
        return await _completeWithToolsOnce(cfg, messages, tools);
      } catch (e) {
        lastError = e;
        attempt += 1;
        if (attempt > cfg.maxRetries) break;
        logger.warn('model',
            'tools request failed (attempt $attempt/${cfg.maxRetries}): ${Logger.redact(e.toString())}');
      }
    }
    throw ModelCallException('带工具补全失败（重试 ${cfg.maxRetries} 次）: $lastError');
  }

  Future<CompletionResult> _completeWithToolsOnce(
    ModelConfig cfg,
    List<ChatMessage> messages,
    List<Map<String, dynamic>>? tools,
  ) async {
    final String key = await _apiKey(cfg);
    final HttpClient client = _client(cfg);
    try {
      final HttpClientRequest req = await client
          .postUrl(_endpoint(cfg, '/chat/completions'))
          .timeout(cfg.timeout);
      _headers(cfg, key).forEach(req.headers.set);
      final Map<String, dynamic> payload = <String, dynamic>{
        'model': cfg.modelId,
        'messages': messages.map((ChatMessage m) => m.toJson()).toList(),
        'temperature': cfg.temperature,
        'max_tokens': cfg.maxTokens,
        'stream': false,
      };
      if (tools != null && tools.isNotEmpty) payload['tools'] = tools;
      req.add(utf8.encode(jsonEncode(payload)));
      final HttpClientResponse res = await req.close().timeout(cfg.timeout);
      final String body = await utf8.decoder.bind(res).join();
      if (res.statusCode != 200) {
        throw ModelCallException('HTTP ${res.statusCode}: ${_safeSnippet(body)}',
            statusCode: res.statusCode);
      }
      final Map<String, dynamic> json = jsonDecode(body) as Map<String, dynamic>;
      final List<dynamic> choices = (json['choices'] as List<dynamic>?) ?? <dynamic>[];
      if (choices.isEmpty) throw ModelCallException('响应无 choices');
      final Map<String, dynamic> first = choices.first as Map<String, dynamic>;
      final Map<dynamic, dynamic> msg =
          (first['message'] is Map) ? first['message'] as Map : <dynamic, dynamic>{};
      final String text = (msg['content']?.toString()) ?? '';
      final List<ToolCall> calls = <ToolCall>[];
      final Object? rawCalls = msg['tool_calls'];
      if (rawCalls is List) {
        for (final Object? c in rawCalls) {
          if (c is Map) calls.add(ToolCall.fromJson(c));
        }
      }
      return CompletionResult(text, calls);
    } on SocketException catch (e) {
      throw ModelCallException('网络不可达: ${e.message}');
    } on TimeoutException {
      throw ModelCallException('请求超时');
    } finally {
      client.close();
    }
  }

  Future<String> _completeOnce(
      ModelConfig cfg, List<ChatMessage> messages) async {
    final String key = await _apiKey(cfg);
    final HttpClient client = _client(cfg);
    try {
      final HttpClientRequest req = await client
          .postUrl(_endpoint(cfg, '/chat/completions'))
          .timeout(cfg.timeout);
      _headers(cfg, key).forEach(req.headers.set);
      final Map<String, dynamic> payload = <String, dynamic>{
        'model': cfg.modelId,
        'messages': messages.map((ChatMessage m) => m.toJson()).toList(),
        'temperature': cfg.temperature,
        'max_tokens': cfg.maxTokens,
        'stream': false,
      };
      // HttpClient 只接受 ASCII 字符串；非 ASCII（如中文 prompt）必须写 UTF-8 字节。
      req.add(utf8.encode(jsonEncode(payload)));
      final HttpClientResponse res = await req.close().timeout(cfg.timeout);
      final String body = await utf8.decoder.bind(res).join();
      if (res.statusCode != 200) {
        throw ModelCallException('HTTP ${res.statusCode}: ${_safeSnippet(body)}',
            statusCode: res.statusCode);
      }
      final Map<String, dynamic> json = jsonDecode(body) as Map<String, dynamic>;
      final List<dynamic> choices = (json['choices'] as List<dynamic>?) ?? <dynamic>[];
      if (choices.isEmpty) throw ModelCallException('响应无 choices');
      final Map<String, dynamic> first = choices.first as Map<String, dynamic>;
      final Object? content = (first['message'] as Map?)?['content'];
      return content?.toString() ?? '';
    } on SocketException catch (e) {
      throw ModelCallException('网络不可达: ${e.message}');
    } on TimeoutException {
      throw ModelCallException('请求超时');
    } finally {
      client.close();
    }
  }

  /// 流式输出。逐块返回 delta，结束时 done=true。
  Stream<StreamChunk> stream(ModelConfig cfg, String prompt,
      {List<ChatMessage>? history, String? systemPrompt}) async* {
    final List<ChatMessage> messages = <ChatMessage>[
      if (systemPrompt != null && systemPrompt.isNotEmpty)
        ChatMessage('system', systemPrompt),
      ...?history,
      ChatMessage('user', prompt),
    ];
    final String key = await _apiKey(cfg);
    final HttpClient client = _client(cfg);
    try {
      final HttpClientRequest req = await client
          .postUrl(_endpoint(cfg, '/chat/completions'))
          .timeout(cfg.timeout);
      _headers(cfg, key).forEach(req.headers.set);
      req.add(utf8.encode(jsonEncode(<String, dynamic>{
        'model': cfg.modelId,
        'messages': messages.map((ChatMessage m) => m.toJson()).toList(),
        'temperature': cfg.temperature,
        'max_tokens': cfg.maxTokens,
        'stream': true,
      })));
      final HttpClientResponse res = await req.close().timeout(cfg.timeout);
      if (res.statusCode != 200) {
        final String body = await utf8.decoder.bind(res).join();
        throw ModelCallException('HTTP ${res.statusCode}: ${_safeSnippet(body)}',
            statusCode: res.statusCode);
      }
      final Stream<String> lines =
          utf8.decoder.bind(res).transform(LineSplitter());
      await for (final String line in lines) {
        if (!line.startsWith('data:')) continue;
        final String data = line.substring(5).trim();
        if (data == '[DONE]') {
          yield const StreamChunk('', true);
          break;
        }
        try {
          final Map<String, dynamic> json = jsonDecode(data) as Map<String, dynamic>;
          final List<dynamic> choices = (json['choices'] as List<dynamic>?) ?? <dynamic>[];
          if (choices.isEmpty) continue;
          final Object? delta =
              (choices.first as Map)['delta'] is Map
                  ? ((choices.first as Map)['delta'] as Map)['content']
                  : null;
          if (delta != null) yield StreamChunk(delta.toString(), false);
        } catch (_) {
          // 忽略无法解析的 SSE 分片，避免单行错误中断整体流。
        }
      }
    } on SocketException catch (e) {
      throw ModelCallException('网络不可达: ${e.message}');
    } on TimeoutException {
      throw ModelCallException('流式请求超时');
    } finally {
      client.close();
    }
  }

  /// 错误响应截断，且绝不回显 Authorization 等敏感头。
  String _safeSnippet(String body) {
    final String redacted = Logger.redact(body);
    return redacted.length > 200 ? '${redacted.substring(0, 200)}…' : redacted;
  }
}
