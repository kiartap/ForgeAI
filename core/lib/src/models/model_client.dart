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
  const ChatMessage(this.role, this.content);
  Map<String, dynamic> toJson() =>
      <String, dynamic>{'role': role, 'content': content};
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
