import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../runtime/cancellation.dart';
import '../tools/logger.dart';
import 'agent_tool_registry.dart';

/// MCP（Model Context Protocol）客户端：stdio 传输 + 换行分隔 JSON-RPC 2.0。
///
/// 意义：不必自己为每个能力写工具，接上现成的 MCP server（filesystem、
/// sqlite、playwright、github…）就多出一批可被模型调用的工具。
///
/// 协议要点（与本实现对应）：
///  - 启动后先 `initialize` 握手，再发 `notifications/initialized`；
///  - `tools/list` 拉取工具（支持 nextCursor 翻页）；
///  - `tools/call` 执行，返回 content 数组（text / image / resource）；
///  - 服务端主动发来的请求（ping / sampling）按能力回应，不支持的回 method not found。
class McpServerConfig {
  McpServerConfig({
    required this.name,
    required this.command,
    this.args = const <String>[],
    this.env = const <String, String>{},
    this.enabled = true,
    this.cwd,
  });

  /// 服务名，用于工具前缀 `mcp.<name>.<tool>`。
  final String name;
  final String command;
  final List<String> args;
  final Map<String, String> env;
  final bool enabled;
  final String? cwd;

  static McpServerConfig? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final String name = (raw['name'] ?? raw['id'] ?? '').toString().trim();
    final String command = (raw['command'] ?? raw['cmd'] ?? '').toString().trim();
    if (name.isEmpty || command.isEmpty) return null;
    final List<String> args = <String>[];
    final Object? rawArgs = raw['args'];
    if (rawArgs is List) {
      for (final Object? a in rawArgs) {
        args.add(a.toString());
      }
    }
    final Map<String, String> env = <String, String>{};
    final Object? rawEnv = raw['env'];
    if (rawEnv is Map) {
      rawEnv.forEach((Object? k, Object? v) {
        env[k.toString()] = v.toString();
      });
    }
    return McpServerConfig(
      name: name,
      command: command,
      args: args,
      env: env,
      enabled: raw['enabled'] != false,
      cwd: raw['cwd']?.toString(),
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'name': name,
        'command': command,
        'args': args,
        'env': env,
        'enabled': enabled,
        if (cwd != null) 'cwd': cwd,
      };
}

/// 一个 MCP 工具的元信息。
class McpToolInfo {
  const McpToolInfo({
    required this.name,
    required this.description,
    required this.inputSchema,
  });

  final String name;
  final String description;
  final Map<String, dynamic> inputSchema;

  static McpToolInfo? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final String name = (raw['name'] ?? '').toString();
    if (name.isEmpty) return null;
    final Object? schema = raw['inputSchema'] ?? raw['input_schema'];
    return McpToolInfo(
      name: name,
      description: (raw['description'] ?? '').toString(),
      inputSchema: schema is Map
          ? schema.map((Object? k, Object? v) => MapEntry(k.toString(), v))
          : <String, dynamic>{'type': 'object', 'properties': <String, dynamic>{}},
    );
  }
}

/// `tools/call` 的结果。
class McpCallResult {
  const McpCallResult({
    required this.ok,
    required this.text,
    this.blocks = const <Map<String, dynamic>>[],
  });

  final bool ok;
  final String text;
  final List<Map<String, dynamic>> blocks;
}

/// 单个 MCP server 的 stdio 会话。
class McpClient {
  McpClient(
    this.config, {
    Logger? logger,
    this.requestTimeout = const Duration(seconds: 30),
    this.startTimeout = const Duration(seconds: 20),
  }) : logger = logger ?? Logger();

  final McpServerConfig config;
  final Logger logger;
  final Duration requestTimeout;
  final Duration startTimeout;

  Process? _process;
  int _nextId = 0;
  final Map<int, Completer<Map<String, dynamic>>> _pending =
      <int, Completer<Map<String, dynamic>>>{};
  final StringBuffer _stderr = StringBuffer();

  /// 写管道串行化：IOSink 的 write/flush 不能并发（并发会抛
  /// "StreamSink is bound to a stream"），所有写出都排进这条队列。
  Future<void> _io = Future<void>.value();
  String serverName = '';
  String serverVersion = '';
  bool _closed = false;

  bool get isRunning => _process != null && !_closed;

  /// 启动并完成握手。失败抛异常（调用方转成状态展示）。
  Future<void> start() async {
    if (_process != null) return;
    final List<String> args = config.args;
    final Map<String, String> env = <String, String>{
      ...Platform.environment,
      ...config.env,
    };
    final Process process = await Process.start(
      config.command,
      args,
      environment: env,
      workingDirectory: config.cwd,
      runInShell: false,
    );
    _process = process;
    _closed = false;
    process.stdout
        .transform<String>(utf8.decoder)
        .transform<String>(const LineSplitter())
        .listen(_onLine, onError: (Object e) {
      logger.warn('mcp:${config.name}', 'stdout 错误: $e');
    });
    process.stderr
        .transform<String>(utf8.decoder)
        .transform<String>(const LineSplitter())
        .listen((String line) {
      if (_stderr.length < 4000) _stderr.writeln(line);
    });
    unawaited(process.exitCode.then((int code) {
      _failAll('MCP server ${config.name} 已退出（code=$code）');
    }));

    final Map<String, dynamic> init = await _request(
      'initialize',
      <String, dynamic>{
        'protocolVersion': '2024-11-05',
        'capabilities': <String, dynamic>{},
        'clientInfo': <String, dynamic>{'name': 'forgeai', 'version': '1.0.0'},
      },
      timeout: startTimeout,
    );
    final Object? info = init['serverInfo'];
    if (info is Map) {
      serverName = (info['name'] ?? '').toString();
      serverVersion = (info['version'] ?? '').toString();
    }
    _notify('notifications/initialized', <String, dynamic>{});
  }

  /// 拉取工具清单（自动翻页）。
  Future<List<McpToolInfo>> listTools() async {
    final List<McpToolInfo> tools = <McpToolInfo>[];
    String? cursor;
    for (int page = 0; page < 20; page++) {
      final Map<String, dynamic> res = await _request(
        'tools/list',
        <String, dynamic>{if (cursor != null) 'cursor': cursor},
      );
      final Object? list = res['tools'];
      if (list is List) {
        for (final Object? raw in list) {
          final McpToolInfo? t = McpToolInfo.fromJson(raw);
          if (t != null) tools.add(t);
        }
      }
      final String? next = res['nextCursor']?.toString();
      if (next == null || next.isEmpty) break;
      cursor = next;
    }
    return tools;
  }

  /// 调用工具。
  Future<McpCallResult> callTool(
      String name, Map<String, dynamic> arguments) async {
    final Map<String, dynamic> res = await _request('tools/call', <String, dynamic>{
      'name': name,
      'arguments': arguments,
    });
    final bool isError = res['isError'] == true;
    final Object? content = res['content'];
    final List<Map<String, dynamic>> blocks = <Map<String, dynamic>>[];
    final StringBuffer text = StringBuffer();
    if (content is List) {
      for (final Object? raw in content) {
        if (raw is! Map) continue;
        final Map<String, dynamic> block =
            raw.map((Object? k, Object? v) => MapEntry(k.toString(), v));
        blocks.add(block);
        if (block['type'] == 'text') {
          if (text.isNotEmpty) text.writeln();
          text.write((block['text'] ?? '').toString());
        } else if (block['type'] == 'image') {
          text.writeln('[image ${block['mimeType'] ?? ''}]');
        } else if (block['type'] == 'resource') {
          text.writeln('[resource ${block['resource'] ?? ''}]');
        }
      }
    }
    if (text.isEmpty) {
      // 少数 server 直接把结果放在 structuredContent / result 里。
      final Object? structured = res['structuredContent'] ?? res['result'];
      if (structured != null) text.write(jsonEncode(structured));
    }
    return McpCallResult(ok: !isError, text: text.toString(), blocks: blocks);
  }

  Future<void> close() async {
    _closed = true;
    _failAll('MCP 会话已关闭');
    final Process? p = _process;
    _process = null;
    if (p == null) return;
    try {
      await _write(<String, dynamic>{
        'jsonrpc': '2.0',
        'method': 'notifications/cancelled',
        'params': <String, dynamic>{'reason': 'client shutdown'},
      }).timeout(const Duration(seconds: 2));
    } catch (_) {}
    try {
      await p.stdin.close();
    } catch (_) {}
    try {
      p.kill(ProcessSignal.sigterm);
    } catch (_) {}
    try {
      await p.exitCode.timeout(const Duration(seconds: 3));
    } catch (_) {
      try {
        p.kill(ProcessSignal.sigkill);
      } catch (_) {}
    }
  }

  /// 最近收集到的 stderr（诊断用）。
  String get stderrTail {
    final String s = _stderr.toString().trimRight();
    if (s.length <= 1200) return s;
    return s.substring(s.length - 1200);
  }

  void _onLine(String line) {
    final String trimmed = line.trim();
    if (trimmed.isEmpty) return;
    Object? decoded;
    try {
      decoded = jsonDecode(trimmed);
    } catch (_) {
      // 有些 server 把日志写到 stdout，跳过非 JSON 行。
      return;
    }
    if (decoded is! Map) return;
    final Map<String, dynamic> msg =
        decoded.map((Object? k, Object? v) => MapEntry(k.toString(), v));
    final Object? id = msg['id'];
    if (msg.containsKey('method') && id != null) {
      _answerServerRequest(id, msg['method'].toString(), msg['params']);
      return;
    }
    if (msg.containsKey('method')) return; // 服务端通知，忽略
    if (id == null) return;
    final int? key = id is int ? id : int.tryParse(id.toString());
    if (key == null) return;
    final Completer<Map<String, dynamic>>? completer = _pending.remove(key);
    if (completer == null || completer.isCompleted) return;
    final Object? err = msg['error'];
    if (err != null) {
      final String message = err is Map
          ? (err['message'] ?? err).toString()
          : err.toString();
      completer.completeError(McpException(message));
      return;
    }
    final Object? result = msg['result'];
    completer.complete(result is Map
        ? result.map((Object? k, Object? v) => MapEntry(k.toString(), v))
        : <String, dynamic>{'result': result});
  }

  bool _answerServerRequest(Object id, String method, Object? params) {
    Map<String, dynamic>? result;
    Map<String, dynamic>? error;
    switch (method) {
      case 'ping':
        result = <String, dynamic>{};
      case 'roots/list':
        result = <String, dynamic>{'roots': <Object>[]};
      default:
        error = <String, dynamic>{
          'code': -32601,
          'message': 'ForgeAI 不支持该请求: $method',
        };
    }
    _send(<String, dynamic>{
      'jsonrpc': '2.0',
      'id': id,
      if (result != null) 'result': result,
      if (error != null) 'error': error,
    });
    return true;
  }

  /// 串行写出一条 JSON-RPC 消息。
  Future<void> _write(Map<String, dynamic> message) {
    final Process? p = _process;
    if (p == null) {
      return Future<void>.error(McpException('MCP server ${config.name} 未启动'));
    }
    final String line = jsonEncode(message);
    final Future<void> done = _io.then((_) async {
      p.stdin.writeln(line);
      await p.stdin.flush().catchError((Object _) {});
    });
    // 队列本身不允许中断：失败的写只影响当前调用方。
    _io = done.catchError((Object _) {});
    return done;
  }

  void _send(Map<String, dynamic> message) {
    unawaited(_write(message).catchError((Object _) {}));
  }

  void _notify(String method, Map<String, dynamic> params) {
    _send(<String, dynamic>{
      'jsonrpc': '2.0',
      'method': method,
      'params': params,
    });
  }

  Future<Map<String, dynamic>> _request(
    String method,
    Map<String, dynamic> params, {
    Duration? timeout,
  }) {
    final int id = ++_nextId;
    final Completer<Map<String, dynamic>> completer =
        Completer<Map<String, dynamic>>();
    _pending[id] = completer;
    return _write(<String, dynamic>{
      'jsonrpc': '2.0',
      'id': id,
      'method': method,
      'params': params,
    }).then((_) => completer.future).timeout(
      timeout ?? requestTimeout,
      onTimeout: () {
        _pending.remove(id);
        throw McpException(
            'MCP ${config.name} 请求超时（$method）${stderrTail.isEmpty ? '' : '：$stderrTail'}');
      },
    );
  }

  void _failAll(String reason) {
    if (_pending.isEmpty) return;
    final List<Completer<Map<String, dynamic>>> all =
        List<Completer<Map<String, dynamic>>>.of(_pending.values);
    _pending.clear();
    for (final Completer<Map<String, dynamic>> c in all) {
      if (!c.isCompleted) c.completeError(McpException(reason));
    }
  }
}

class McpException implements Exception {
  McpException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 一个 MCP server 的连接状态。
class McpServerStatus {
  McpServerStatus({
    required this.config,
    required this.ok,
    this.error,
    this.tools = const <McpToolInfo>[],
    this.client,
  });

  final McpServerConfig config;
  final bool ok;
  final String? error;
  final List<McpToolInfo> tools;
  final McpClient? client;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'name': config.name,
        'command': config.command,
        'args': config.args,
        'enabled': config.enabled,
        'ok': ok,
        if (error != null) 'error': error,
        'tools': <Map<String, dynamic>>[
          for (final McpToolInfo t in tools)
            <String, dynamic>{
              'name': t.name,
              'description': t.description,
              'input_schema': t.inputSchema,
            },
        ],
      };
}

/// 管理多个 MCP server，并把它们的工具注册进 [AgentToolRegistry]。
class McpManager {
  McpManager({Logger? logger}) : logger = logger ?? Logger();

  final Logger logger;

  final Map<String, McpServerStatus> _servers = <String, McpServerStatus>{};
  AgentToolRegistry? _registry;
  List<McpServerConfig> _configs = const <McpServerConfig>[];

  List<McpServerStatus> get servers => _servers.values.toList(growable: false);

  /// 启动全部启用的 server，并把工具注册到 [registry]。
  Future<List<McpServerStatus>> load(
    List<McpServerConfig> configs, {
    AgentToolRegistry? registry,
  }) async {
    if (registry != null) _registry = registry;
    _configs = configs;
    await _disposeClients(unregister: true);
    for (final McpServerConfig cfg in configs) {
      if (!cfg.enabled) {
        _servers[cfg.name] = McpServerStatus(
          config: cfg,
          ok: false,
          error: '已停用',
        );
        continue;
      }
      final McpClient client = McpClient(cfg, logger: logger);
      try {
        await client.start();
        final List<McpToolInfo> tools = await client.listTools();
        _servers[cfg.name] =
            McpServerStatus(config: cfg, ok: true, tools: tools, client: client);
        _registerTools(cfg, client, tools);
        logger.info('mcp', '已连接 ${cfg.name}（${tools.length} 个工具）');
      } catch (e) {
        try {
          await client.close();
        } catch (_) {}
        _servers[cfg.name] = McpServerStatus(
          config: cfg,
          ok: false,
          error: e.toString(),
        );
        logger.warn('mcp', '连接 ${cfg.name} 失败: $e');
      }
    }
    return servers;
  }

  /// 仅刷新某个 server。
  Future<McpServerStatus> reloadOne(McpServerConfig cfg,
      {AgentToolRegistry? registry}) async {
    if (registry != null) _registry = registry;
    final McpServerStatus? old = _servers.remove(cfg.name);
    if (old?.client != null) {
      if (_registry != null) _registry!.unregister('mcp:${cfg.name}');
      try {
        await old!.client!.close();
      } catch (_) {}
    }
    if (!cfg.enabled) {
      final McpServerStatus s =
          McpServerStatus(config: cfg, ok: false, error: '已停用');
      _servers[cfg.name] = s;
      return s;
    }
    final McpClient client = McpClient(cfg, logger: logger);
    try {
      await client.start();
      final List<McpToolInfo> tools = await client.listTools();
      _servers[cfg.name] =
          McpServerStatus(config: cfg, ok: true, tools: tools, client: client);
      _registerTools(cfg, client, tools);
      return _servers[cfg.name]!;
    } catch (e) {
      try {
        await client.close();
      } catch (_) {}
      final McpServerStatus s =
          McpServerStatus(config: cfg, ok: false, error: e.toString());
      _servers[cfg.name] = s;
      return s;
    }
  }

  /// 用最近一次加载的配置整体重连（配置改完调这个）。
  Future<List<McpServerStatus>> reloadAll() => load(_configs, registry: _registry);

  List<Map<String, dynamic>> toJsonList() =>
      servers.map((McpServerStatus s) => s.toJson()).toList(growable: false);

  Future<void> close() => _disposeClients(unregister: true);

  Future<void> _disposeClients({bool unregister = false}) async {
    for (final McpServerStatus s in _servers.values) {
      if (unregister && _registry != null) {
        _registry!.unregister('mcp:${s.config.name}');
      }
      try {
        await s.client?.close();
      } catch (_) {}
    }
    _servers.clear();
  }

  void _registerTools(
      McpServerConfig cfg, McpClient client, List<McpToolInfo> tools) {
    final AgentToolRegistry? registry = _registry;
    if (registry == null) return;
    for (final McpToolInfo t in tools) {
      final String fullName = 'mcp.${cfg.name}.${t.name}';
      final Map<String, dynamic> schema = t.inputSchema.isEmpty
          ? <String, dynamic>{'type': 'object', 'properties': <String, dynamic>{}}
          : t.inputSchema;
      registry.registerLocal(
        owner: 'mcp:${cfg.name}',
        name: fullName,
        description: t.description.isEmpty
            ? 'MCP 工具 ${t.name}（来自 ${cfg.name}）'
            : '${t.description}（MCP: ${cfg.name}）',
        inputSchema: schema,
        handler: (Map<String, dynamic> args, {CancelToken? cancel}) async {
          final McpCallResult r = await client.callTool(t.name, args);
          if (!r.ok) {
            throw McpException(r.text.isEmpty ? 'MCP 工具返回错误' : r.text);
          }
          return <String, dynamic>{'ok': true, 'text': r.text};
        },
      );
    }
  }
}
