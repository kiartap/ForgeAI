import 'dart:convert';

import '../rpc/json_rpc.dart';

/// JSON-RPC bridge between host and plugins (2.4: plugins only reach host
/// capabilities through this bridge; host enforces permissions).
class PluginBridge {
  /// Handlers exposed by the host to plugins, keyed by method name.
  final Map<String, Future<Object?> Function(Object? params)> _handlers = {};

  void registerHandler(String method, Future<Object?> Function(Object? params) fn) =>
      _handlers[method] = fn;

  /// Handle an incoming message (request or notification) from a plugin.
  Future<String?> handle(String raw) async {
    final msg = JsonRpc.parse(raw);
    switch (msg.type) {
      case RpcMessageType.request:
        try {
          final fn = _handlers[msg.method];
          if (fn == null) {
            return jsonEncode(JsonRpc.errorResponse(msg.id, -32601, 'method not found: ${msg.method}'));
          }
          final result = await fn(msg.params);
          return jsonEncode(JsonRpc.response(msg.id, result));
        } catch (e) {
          return jsonEncode(JsonRpc.errorResponse(msg.id, -32000, '$e'));
        }
      case RpcMessageType.notification:
        // fire and forget
        final fn = _handlers[msg.method];
        if (fn != null) fn(msg.params);
        return null;
      default:
        return null;
    }
  }
}