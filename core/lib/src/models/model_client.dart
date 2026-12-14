import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import 'model_config.dart';

/// Minimal OpenAI-compatible chat client with streaming support (2.3).
class ModelClient {
  final ModelConfig config;
  final http.Client _client;

  ModelClient(this.config, [http.Client? client]) : _client = client ?? http.Client();

  Uri get _chatUri => Uri.parse('${config.baseUrl.replaceAll(RegExp(r'/$'), '')}/chat/completions');

  Map<String, String> get _headers => {
        'Content-Type': 'application/json',
        'Authorization': 'Bearer ${config.apiKey}',
      };

  /// Non-streaming completion.
  Future<String> chat(List<Map<String, String>> messages) async {
    final body = jsonEncode({
      'model': config.model,
      'messages': messages,
      'temperature': config.temperature,
      'max_tokens': config.maxTokens,
      'stream': false,
    });

    var attempt = 0;
    while (true) {
      try {
        final resp = await _client
            .post(_chatUri, headers: _headers, body: body)
            .timeout(config.timeout);
        if (resp.statusCode == 200) {
          final data = jsonDecode(utf8.decode(resp.bodyBytes)) as Map<String, Object?>;
          final choices = data['choices'] as List? ?? const [];
          if (choices.isEmpty) throw StateError('empty choices');
          final msg = (choices.first as Map)['message'] as Map;
          final content = msg['content']?.toString() ?? '';
          return content;
        }
        final err = _extractError(resp.body);
        if (resp.statusCode == 429 || resp.statusCode >= 500) {
          if (++attempt > config.maxRetries) throw ModelException('status ${resp.statusCode}: $err');
          await Future.delayed(Duration(milliseconds: 500 * attempt * attempt));
          continue;
        }
        throw ModelException('status ${resp.statusCode}: $err');
      } catch (e) {
        if (e is ModelException) rethrow;
        if (++attempt > config.maxRetries) throw ModelException('request failed: $e');
        await Future.delayed(Duration(milliseconds: 300 * attempt));
      }
    }
  }

  /// Streaming completion. Emits content deltas.
  Stream<String> chatStream(List<Map<String, String>> messages) async* {
    final body = jsonEncode({
      'model': config.model,
      'messages': messages,
      'temperature': config.temperature,
      'max_tokens': config.maxTokens,
      'stream': true,
    });

    final req = http.Request('POST', _chatUri)
      ..headers.addAll(_headers)
      ..body = body;
    final streamed = await _client.send(req).timeout(config.timeout);

    if (streamed.statusCode != 200) {
      final err = await streamed.stream.bytesToString();
      throw ModelException('status ${streamed.statusCode}: ${_extractError(err)}');
    }

    await for (final line in streamed.stream.transform(utf8.decoder).transform(const LineSplitter())) {
      if (!line.startsWith('data:')) continue;
      final payload = line.substring(5).trim();
      if (payload == '[DONE]') break;
      try {
        final data = jsonDecode(payload) as Map<String, Object?>;
        final choices = data['choices'] as List? ?? const [];
        if (choices.isEmpty) continue;
        final delta = (choices.first as Map)['delta'] as Map? ?? const {};
        final content = delta['content']?.toString();
        if (content != null && content.isNotEmpty) yield content;
      } catch (_) {/* skip malformed chunk */}
    }
  }

  /// Test connectivity (2.3: connection test).
  Future<bool> testConnection() async {
    try {
      await _client
          .get(Uri.parse('${config.baseUrl.replaceAll(RegExp(r'/$'), '')}/models'),
              headers: _headers)
          .timeout(const Duration(seconds: 15));
      return true;
    } catch (_) {
      return false;
    }
  }

  String _extractError(String body) {
    try {
      final m = jsonDecode(body) as Map<String, Object?>;
      return m['error']?.toString() ?? body;
    } catch (_) {
      return body;
    }
  }

  void close() => _client.close();
}

class ModelException implements Exception {
  final String message;
  ModelException(this.message);
  @override
  String toString() => 'ModelException: $message';
}