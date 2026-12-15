/// JSON-RPC 2.0 编解码。
///
/// 区分 request / response(result|error) / notification，解析失败返回 parseError。
/// 该格式同时用于进程内与跨进程（stdio / WebSocket），保持消息一致。

import 'dart:convert';

class RpcMessageType {
  static const String request = 'request';
  static const String result = 'result';
  static const String error = 'error';
  static const String notification = 'notification';
  static const String parseError = 'parseError';
}

class RpcMessage {
  final String type;
  final Object? id;
  final String? method;
  final Object? params;
  final Object? result;
  final Map<String, dynamic>? error;

  const RpcMessage._({
    required this.type,
    this.id,
    this.method,
    this.params,
    this.result,
    this.error,
  });

  factory RpcMessage.request(Object id, String method, [Object? params]) {
    return RpcMessage._(
        type: RpcMessageType.request, id: id, method: method, params: params);
  }

  factory RpcMessage.notification(String method, [Object? params]) {
    return RpcMessage._(
        type: RpcMessageType.notification, method: method, params: params);
  }

  factory RpcMessage.response(Object id, Object result) {
    return RpcMessage._(type: RpcMessageType.result, id: id, result: result);
  }

  factory RpcMessage.errorResponse(
      Object? id, int code, String message, [Object? data]) {
    return RpcMessage._(
      type: RpcMessageType.error,
      id: id,
      error: <String, dynamic>{
        'code': code,
        'message': message,
        if (data != null) 'data': data,
      },
    );
  }

  factory RpcMessage.parseError([String detail = '']) {
    return RpcMessage._(
      type: RpcMessageType.parseError,
      error: <String, dynamic>{
        'code': -32700,
        'message': 'Parse error${detail.isEmpty ? '' : ': $detail'}',
      },
    );
  }

  bool get isRequest => type == RpcMessageType.request;
  bool get isNotification => type == RpcMessageType.notification;
  bool get isError =>
      type == RpcMessageType.error || type == RpcMessageType.parseError;

  String toJsonString() {
    final Map<String, dynamic> m = <String, dynamic>{'jsonrpc': '2.0'};
    switch (type) {
      case RpcMessageType.request:
        m['id'] = id;
        m['method'] = method;
        if (params != null) m['params'] = params;
        break;
      case RpcMessageType.notification:
        m['method'] = method;
        if (params != null) m['params'] = params;
        break;
      case RpcMessageType.result:
        m['id'] = id;
        m['result'] = result;
        break;
      case RpcMessageType.error:
        m['id'] = id;
        m['error'] = error;
        break;
    }
    return jsonEncode(m);
  }

  /// 从 JSON 文本解析。任何异常都归一化为 parseError，保证调用方健壮。
  static RpcMessage parse(String text) {
    Object? decoded;
    try {
      decoded = jsonDecode(text);
    } catch (_) {
      return RpcMessage.parseError();
    }
    if (decoded is! Map) return RpcMessage.parseError('not an object');
    final Map<dynamic, dynamic> m = decoded;
    if (m['jsonrpc'] != '2.0') {
      return RpcMessage.parseError('invalid version');
    }
    if (m.containsKey('error')) {
      return RpcMessage._(
        type: RpcMessageType.error,
        id: m['id'],
        error: (m['error'] is Map)
            ? Map<String, dynamic>.from(m['error'] as Map)
            : <String, dynamic>{'code': -32603, 'message': 'invalid error'},
      );
    }
    if (m.containsKey('result')) {
      return RpcMessage._(
          type: RpcMessageType.result, id: m['id'], result: m['result']);
    }
    if (m['method'] is String) {
      final bool hasId = m.containsKey('id') && m['id'] != null;
      return RpcMessage._(
        type: hasId ? RpcMessageType.request : RpcMessageType.notification,
        id: hasId ? m['id'] : null,
        method: m['method'] as String,
        params: m['params'],
      );
    }
    return RpcMessage.parseError('missing method/result/error');
  }

  Map<String, dynamic> toMap() {
    final Map<String, dynamic> m = <String, dynamic>{'jsonrpc': '2.0'};
    if (id != null) m['id'] = id;
    if (method != null) m['method'] = method;
    if (params != null) m['params'] = params;
    if (result != null) m['result'] = result;
    if (error != null) m['error'] = error;
    return m;
  }
}
