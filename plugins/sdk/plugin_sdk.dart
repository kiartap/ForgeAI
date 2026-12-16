/// ForgeAI 插件 SDK —— 插件侧使用的轻量 JSON-RPC 客户端。
///
/// 插件是一个独立 Dart 进程，通过 stdio 与宿主通信：
///  - 启动时在 stdout 打印一行 descriptor（plugin / api_version）完成握手；
///  - 之后每行 stdout 是一条 JSON-RPC 请求/通知；
///  - 宿主响应与宿主主动调用从 stdin 读入，按 id 分派。
///
/// 用法：
/// ```dart
/// final plugin = ForgePlugin(pluginId: 'com.example.demo', apiVersion: 1);
/// plugin.on('host.ping', (params) async => {'pong': true}); // 暴露给宿主的能力
/// await plugin.run((p) async {
///   final caps = await p.call('host.capabilities');
///   await p.notify('log', 'hello');
/// });
/// ```
///
/// SDK 只依赖 dart:io / dart:convert，插件目录无需 pubspec 即可 `dart run`。

import 'dart:async';
import 'dart:convert';
import 'dart:io';

class PluginRpcError implements Exception {
  final int code;
  final String message;
  const PluginRpcError(this.code, this.message);
  @override
  String toString() => 'PluginRpcError($code): $message';
}

class ForgePlugin {
  final String pluginId;
  final int apiVersion;
  final Stream<List<int>> input;
  final IOSink output;

  int _nextId = 0;
  final Map<int, Completer<Map<String, dynamic>>> _pending =
      <int, Completer<Map<String, dynamic>>>{};
  final Map<String, Future<Object?> Function(Object?)> _handlers =
      <String, Future<Object?> Function(Object?)>{};

  StreamSubscription<String>? _sub;
  bool _inputClosed = false;

  /// 已注册的插件工具处理器：工具名 -> 执行函数。
  final Map<String, Future<Object?> Function(Map<String, dynamic> args)>
      _toolHandlers =
      <String, Future<Object?> Function(Map<String, dynamic> args)>{};
  bool _toolDispatcherInstalled = false;

  /// 已注册的提示词钩子处理器：钩子名 -> 转换函数。
  final Map<String, Future<Object?> Function(Map<String, dynamic> ctx)>
      _promptHandlers =
      <String, Future<Object?> Function(Map<String, dynamic> ctx)>{};
  bool _promptDispatcherInstalled = false;

  ForgePlugin({
    required this.pluginId,
    this.apiVersion = 1,
    Stream<List<int>>? input,
    IOSink? output,
  })  : input = input ?? stdin,
        output = output ?? stdout;

  /// 注册一个供宿主调用的方法。
  void on(String method, Future<Object?> Function(Object? params) handler) =>
      _handlers[method] = handler;

  /// 向主控 Agent 注册一个工具，并本地登记其执行器。
  ///
  /// [handler] 在模型（通过宿主）调用该工具时执行，[args] 为 JSON 参数对象。
  /// 返回的对象会作为工具结果回灌给模型。注册在插件 run() 的 body 中调用即可。
  Future<void> registerTool({
    required String name,
    required String description,
    Map<String, dynamic>? inputSchema,
    String? permission,
    required Future<Object?> Function(Map<String, dynamic> args) handler,
  }) async {
    // 首次注册时安装唯一的 tool.invoke 分发器。
    if (!_toolDispatcherInstalled) {
      _toolDispatcherInstalled = true;
      on('tool.invoke', (Object? params) async {
        final Map<String, dynamic> p = params is Map
            ? Map<String, dynamic>.from(params)
            : <String, dynamic>{};
        final String toolName = (p['name'] as String?) ?? '';
        final Map<String, dynamic> args = p['arguments'] is Map
            ? Map<String, dynamic>.from(p['arguments'] as Map)
            : <String, dynamic>{};
        final Future<Object?> Function(Map<String, dynamic> args)? h =
            _toolHandlers[toolName];
        if (h == null) {
          return <String, dynamic>{
            'error': <String, dynamic>{'code': -32601, 'message': 'unknown tool: $toolName'},
          };
        }
        try {
          final Object? result = await h(args);
          return <String, dynamic>{'ok': true, 'result': result};
        } catch (e) {
          return <String, dynamic>{
            'ok': false,
            'error': <String, dynamic>{'code': -32000, 'message': e.toString()},
          };
        }
      });
    }
    _toolHandlers[name] = handler;
    final Map<String, dynamic> payload = <String, dynamic>{
      'name': name,
      'description': description,
      'input_schema': inputSchema ?? <String, dynamic>{
        'type': 'object',
        'properties': <String, dynamic>{},
      },
    };
    if (permission != null) payload['permission'] = permission;
    await call('tool.register', payload);
  }

  /// 注册一个 AI 提示词钩子（需要在 manifest 声明并授权 `prompt` 权限）。
  ///
  /// [stage]：`system`（子 Agent 系统提示词）/ `user`（任务输入）/
  /// `plan`（主控规划提示词）/ `summary`（总结提示词）/ `*`（全部）。
  /// [handler] 收到 `{stage, hook, prompt, context}`，可返回：
  ///  - `{'prompt': '完整替换文本'}`
  ///  - `{'prepend': '前缀', 'append': '后缀'}`
  ///  - 纯字符串（完整替换）
  Future<void> registerPromptHook({
    required String name,
    String stage = 'system',
    int priority = 0,
    required Future<Object?> Function(Map<String, dynamic> ctx) handler,
  }) async {
    if (!_promptDispatcherInstalled) {
      _promptDispatcherInstalled = true;
      on('prompt.transform', (Object? params) async {
        final Map<String, dynamic> p = params is Map
            ? Map<String, dynamic>.from(params)
            : <String, dynamic>{};
        final String hookName = (p['hook'] as String?) ?? '';
        final handler = _promptHandlers[hookName];
        if (handler == null) {
          return <String, dynamic>{
            'error': <String, dynamic>{
              'code': -32601,
              'message': 'unknown prompt hook: $hookName',
            },
          };
        }
        try {
          return await handler(p);
        } catch (e) {
          return <String, dynamic>{
            'error': <String, dynamic>{'code': -32000, 'message': e.toString()},
          };
        }
      });
    }
    _promptHandlers[name] = handler;
    await call('prompt.register', <String, dynamic>{
      'name': name,
      'stage': stage,
      'priority': priority,
    });
  }

  /// 握手并进入消息循环；[body] 可执行初始化调用，返回后保持监听直到宿主关闭 stdin。
  Future<void> run([Future<void> Function(ForgePlugin plugin)? body]) async {
    // 首行 descriptor —— 宿主据此校验身份与 API 版本。
    output.writeln(jsonEncode(<String, dynamic>{
      'plugin': pluginId,
      'api_version': apiVersion,
      'status': 'initialized',
    }));

    final Completer<void> done = Completer<void>();
    _sub = input
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen(
          _onLine,
          onDone: () {
            _inputClosed = true;
            for (final c in _pending.values) {
              if (!c.isCompleted) {
                c.completeError(const PluginRpcError(-32001, 'host closed stdin'));
              }
            }
            _pending.clear();
            if (!done.isCompleted) done.complete();
          },
          onError: (Object e) {
            _inputClosed = true;
            if (!done.isCompleted) done.completeError(e);
          },
        );

    if (body != null) await body(this);
    await done.future;
  }

  void _onLine(String line) {
    final String text = line.trim();
    if (text.isEmpty) return;
    Object? decoded;
    try {
      decoded = jsonDecode(text);
    } catch (_) {
      return;
    }
    if (decoded is! Map) return;
    final Map<dynamic, dynamic> m = decoded;
    if (m['jsonrpc'] != '2.0') return;

    // 对我们请求的响应。
    if (m.containsKey('result') || m.containsKey('error')) {
      final Object? rawId = m['id'];
      final int? id = rawId is num ? rawId.toInt() : null;
      if (id == null) return;
      final Completer<Map<String, dynamic>>? c = _pending.remove(id);
      if (c == null || c.isCompleted) return;
      if (m.containsKey('error')) {
        final Map e = (m['error'] as Map?) ?? <dynamic, dynamic>{};
        c.completeError(PluginRpcError(
          (e['code'] as num?)?.toInt() ?? -32603,
          (e['message'] as String?) ?? 'rpc error',
        ));
      } else {
        c.complete(Map<String, dynamic>.from(m));
      }
      return;
    }

    final Object? method = m['method'];
    if (method is! String) return;
    final bool hasId = m.containsKey('id') && m['id'] != null;

    if (!hasId) {
      // 宿主发来的通知：交给本地 handler（无响应）。
      final handler = _handlers[method];
      if (handler != null) handler(m['params']);
      return;
    }

    // 宿主主动调用：执行本地 handler 并回响应。
    final Object? id = m['id'];
    final handler = _handlers[method];
    if (handler == null) {
      output.writeln(jsonEncode(<String, dynamic>{
        'jsonrpc': '2.0',
        'id': id,
        'error': <String, dynamic>{'code': -32601, 'message': 'method not found: $method'},
      }));
      return;
    }
    handler(m['params']).then((Object? result) {
      output.writeln(jsonEncode(<String, dynamic>{
        'jsonrpc': '2.0',
        'id': id,
        'result': result ?? <String, dynamic>{},
      }));
    }).catchError((Object e) {
      output.writeln(jsonEncode(<String, dynamic>{
        'jsonrpc': '2.0',
        'id': id,
        'error': <String, dynamic>{'code': -32000, 'message': e.toString()},
      }));
    });
  }

  /// 调用宿主能力，返回 result 字段。
  Future<Object?> call(String method, [Object? params]) async {
    if (_inputClosed) {
      throw const PluginRpcError(-32001, 'host closed stdin');
    }
    final int id = ++_nextId;
    final Completer<Map<String, dynamic>> c = Completer<Map<String, dynamic>>();
    _pending[id] = c;
    final Map<String, dynamic> msg = <String, dynamic>{
      'jsonrpc': '2.0',
      'id': id,
      'method': method,
    };
    if (params != null) msg['params'] = params;
    output.writeln(jsonEncode(msg));
    try {
      final Map<String, dynamic> resp = await c.future.timeout(const Duration(seconds: 60));
      return resp['result'];
    } on TimeoutException {
      _pending.remove(id);
      throw PluginRpcError(-32002, 'call timeout: $method');
    }
  }

  /// 向宿主发送一条通知（无响应）。
  void notify(String method, [Object? params]) {
    if (_inputClosed) return;
    final Map<String, dynamic> msg = <String, dynamic>{
      'jsonrpc': '2.0',
      'method': method,
    };
    if (params != null) msg['params'] = params;
    output.writeln(jsonEncode(msg));
  }

  Future<void> close() async {
    await _sub?.cancel();
  }
}
