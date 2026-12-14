import 'dart:convert';

/// JSON-RPC 2.0 implementation shared by agents, plugins and transports.
class JsonRpc {
  static const version = '2.0';

  static Map<String, Object?> request(Object id, String method, [Object? params]) => {
    'jsonrpc': version,
    'id': id,
    'method': method,
    if (params != null) 'params': params,
  };

  static Map<String, Object?> response(Object? id, Object? result) => {
    'jsonrpc': version,
    'id': id,
    'result': result,
  };

  static Map<String, Object?> errorResponse(Object? id, int code, String message, [Object? data]) => {
    'jsonrpc': version,
    'id': id,
    'error': {
      'code': code,
      'message': message,
      if (data != null) 'data': data,
    },
  };

  static Map<String, Object?> notification(String method, [Object? params]) => {
    'jsonrpc': version,
    'method': method,
    if (params != null) 'params': params,
  };

  /// Parse and classify an incoming JSON-RPC message.
  static RpcMessage parse(String raw) {
    final Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } catch (e) {
      return RpcMessage.parseError('Invalid JSON: $e');
    }
    if (decoded is! Map) return RpcMessage.parseError('Message must be a JSON object');
    final m = Map<String, Object?>.from(decoded);
    if (m['jsonrpc'] != version) return RpcMessage.parseError('jsonrpc must be "2.0"');
    if (m['method'] != null && m['error'] == null && m['result'] == null) {
      final hasId = m.containsKey('id');
      return hasId
          ? RpcMessage.request(m['id'], m['method'] as String, m['params'])
          : RpcMessage.notification(m['method'] as String, m['params']);
    }
    if (m.containsKey('error')) {
      return RpcMessage.error(m['id'], m['error']);
    }
    if (m.containsKey('result')) {
      return RpcMessage.result(m['id'], m['result']);
    }
    return RpcMessage.parseError('Invalid request');
  }
}

class RpcMessage {
  final RpcMessageType type;
  final Object? id;
  final String? method;
  final Object? params;
  final Object? result;
  final Object? error;
  final String? parseError;

  RpcMessage._(this.type, {this.id, this.method, this.params, this.result, this.error, this.parseError});

  factory RpcMessage.request(Object? id, String method, Object? params) =>
      RpcMessage._(RpcMessageType.request, id: id, method: method, params: params);
  factory RpcMessage.notification(String method, Object? params) =>
      RpcMessage._(RpcMessageType.notification, method: method, params: params);
  factory RpcMessage.result(Object? id, Object? result) =>
      RpcMessage._(RpcMessageType.result, id: id, result: result);
  factory RpcMessage.error(Object? id, Object? error) =>
      RpcMessage._(RpcMessageType.error, id: id, error: error);
  factory RpcMessage.parseError(String msg) =>
      RpcMessage._(RpcMessageType.parseError, parseError: msg);
}

enum RpcMessageType { request, notification, result, error, parseError }
