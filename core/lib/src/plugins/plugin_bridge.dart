/// 插件 JSON-RPC 桥。
///
/// 插件不能直接访问宿主内部对象，只能通过此桥调用宿主暴露的能力。
/// 宿主按 manifest 与用户授权放行；未知方法返回 -32601，未授权返回 -32003。

import '../rpc/json_rpc.dart';
import '../tools/logger.dart';
import 'plugin.dart';

class PluginBridge {
  final PluginManager plugins;
  final Logger logger;
  final String pluginId;
  final Map<String, Future<Object?> Function(Object? params)> _handlers =
      <String, Future<Object?> Function(Object? params)>{};

  PluginBridge({
    required this.plugins,
    required this.pluginId,
    Logger? logger,
  }) : logger = logger ?? Logger();

  /// 注册一个桥方法，以及调用它所需的权限（wireName，null 表示无权限要求）。
  void registerHandler(
    String method,
    String? requiredPermission,
    Future<Object?> Function(Object? params) handler,
  ) {
    _handlers[method] = (Object? params) async {
      if (requiredPermission != null &&
          !plugins.hasPermission(pluginId, requiredPermission)) {
        throw PluginRpcException(
            -32003, 'permission denied: $requiredPermission');
      }
      return handler(params);
    };
  }

  /// 处理一条 JSON-RPC 请求字符串，返回响应字符串（notification 返回 null）。
  Future<String?> handle(String text) async {
    RpcMessage msg;
    try {
      msg = RpcMessage.parse(text);
    } catch (e) {
      return RpcMessage.errorResponse(null, -32700, 'parse error')
          .toJsonString();
    }
    if (msg.isError) return msg.toJsonString();
    if (msg.isNotification) {
      // notification 不期望响应
      return null;
    }
    if (!msg.isRequest) {
      return RpcMessage.errorResponse(msg.id, -32600, 'invalid request')
          .toJsonString();
    }
    final String method = msg.method ?? '';
    final Future<Object?> Function(Object? params)? h = _handlers[method];
    if (h == null) {
      return RpcMessage.errorResponse(
              msg.id, -32601, 'method not found: $method')
          .toJsonString();
    }
    try {
      final Object? result = await h(msg.params);
      return RpcMessage.response(msg.id ?? 0, result ?? <String, dynamic>{})
          .toJsonString();
    } on PluginRpcException catch (e) {
      return RpcMessage.errorResponse(msg.id, e.code, e.message).toJsonString();
    } catch (e) {
      // 插件崩溃隔离：标记插件，返回错误，宿主状态不受影响。
      plugins.markCrashed(pluginId, e.toString());
      logger.error('plugin:$pluginId',
          'handler $method crashed: ${Logger.redact(e.toString())}');
      return RpcMessage.errorResponse(msg.id, -32000, 'plugin error')
          .toJsonString();
    }
  }
}

class PluginRpcException implements Exception {
  final int code;
  final String message;
  PluginRpcException(this.code, this.message);
  @override
  String toString() => 'PluginRpcException($code): $message';
}
