/// 工具注册中心（供模型 function calling 调用）。
///
/// 两种工具来源：
///  1. 插件工具：插件通过宿主能力 `tool.register` 把自己的工具登记到这里，
///     调用时由 [callTool] 路由回注册它的插件进程执行；
///  2. 宿主内置工具：宿主通过 [registerLocal] 直接注册本地处理函数
///     （如读写文件、搜索、执行命令），调用时在当前进程内执行。
///
/// 主控 Agent 调用模型时，注册的全部工具以 OpenAI function-calling 的 `tools`
/// 定义一并提交，模型返回的 tool_calls 由本中心路由执行，结果回灌模型形成回路。
///
/// 设计要点：
///  - 不直接依赖 PluginRunner（避免 plugins <-> runner 循环依赖），调用通过注入的
///    [callTool] 回调完成（生产装配指向 PluginRunner.call）。
///  - 同名工具：后注册者覆盖，并记下归属插件；插件卸载时只清理它自己注册的工具。
///  - 权限：插件工具注册/调用时校验插件是否已授予所需的宿主权限，未授权直接拒绝。

import 'dart:convert';

import '../models/model_client.dart';
import '../runtime/cancellation.dart';

/// 本地工具处理函数签名。
typedef LocalToolHandler = Future<Object?> Function(
  Map<String, dynamic> args, {
  CancelToken? cancel,
});

/// 一条已注册的工具定义。
class RegisteredTool {
  final String name;
  final String pluginId;
  final String description;
  final Map<String, dynamic> inputSchema;
  final String? requiredPermission;

  /// 宿主内置工具的本地处理函数；插件工具为 null。
  final LocalToolHandler? localHandler;

  const RegisteredTool({
    required this.name,
    required this.pluginId,
    required this.description,
    required this.inputSchema,
    this.requiredPermission,
    this.localHandler,
  });

  bool get isLocal => localHandler != null;

  /// 给 OpenAI 兼容接口使用的函数名：仅保留 [A-Za-z0-9_-]。
  /// 很多上游会拒绝带 `.` 的函数名（HTTP 400），因此把 `fs.read` 这类内部名转成 `fs_read`，
  /// 模型返回后再由 [AgentToolRegistry.resolveName] 映射回内部工具名。
  static String openAiName(String name) =>
      name.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_');

  /// OpenAI function-calling 的 tools 数组元素。
  Map<String, dynamic> toOpenAITool() => <String, dynamic>{
        'type': 'function',
        'function': <String, dynamic>{
          'name': openAiName(name),
          'description': description,
          'parameters': inputSchema,
        },
      };

  Map<String, dynamic> toJson() => <String, dynamic>{
        'name': name,
        'plugin_id': pluginId,
        'description': description,
        'input_schema': inputSchema,
        'required_permission': requiredPermission,
        'local': isLocal,
      };
}

/// 一次工具调用的执行结果。
class ToolInvocationResult {
  final bool ok;
  final Object? value;
  final String? error;

  const ToolInvocationResult._({
    required this.ok,
    this.value,
    this.error,
  });

  factory ToolInvocationResult.success(Object? value) =>
      ToolInvocationResult._(ok: true, value: value);

  factory ToolInvocationResult.fail(String error) =>
      ToolInvocationResult._(ok: false, error: error);

  /// 回灌给模型时的紧凑文本。
  String toModelText() {
    if (!ok) return 'ERROR: $error';
    final Object? v = value;
    if (v is String) return v;
    return _encode(v);
  }

  static String _encode(Object? v) {
    if (v == null) return '';
    try {
      return jsonEncode(v);
    } catch (_) {
      return v.toString();
    }
  }
}

/// 工具注册中心。
class AgentToolRegistry {
  final Map<String, RegisteredTool> _tools = <String, RegisteredTool>{};

  /// 调用插件方法的回调，由装配层注入（指向 PluginRunner.call）。
  /// 签名：(pluginId, method, params) -> RpcMessage 风格 result/error 的响应。
  final Future<Object?> Function(
    String pluginId,
    String method,
    Object? params,
  )? callTool;

  /// 权限判定回调：(pluginId, wirePermission) -> bool。为 null 时不额外校验。
  final bool Function(String pluginId, String permission)? hasPermission;

  AgentToolRegistry({this.callTool, this.hasPermission});

  int get count => _tools.length;

  List<RegisteredTool> get all => _tools.values.toList(growable: false);

  /// 登记插件工具。返回注册后的定义；非法参数抛出 [ArgumentError]。
  RegisteredTool register({
    required String pluginId,
    required String name,
    required String description,
    Map<String, dynamic>? inputSchema,
    String? requiredPermission,
  }) {
    if (pluginId.isEmpty) throw ArgumentError.value(pluginId, 'pluginId', '不能为空');
    if (name.isEmpty) throw ArgumentError.value(name, 'name', '不能为空');
    if (description.isEmpty) {
      throw ArgumentError.value(description, 'description', '不能为空');
    }
    if (requiredPermission != null &&
        hasPermission != null &&
        !hasPermission!(pluginId, requiredPermission)) {
      throw StateError('permission denied: $requiredPermission');
    }
    final RegisteredTool tool = RegisteredTool(
      name: name,
      pluginId: pluginId,
      description: description,
      inputSchema: inputSchema ?? <String, dynamic>{
        'type': 'object',
        'properties': <String, dynamic>{},
      },
      requiredPermission: requiredPermission,
    );
    _tools[name] = tool;
    return tool;
  }

  /// 登记宿主内置工具（本地处理函数，不经过插件进程）。
  RegisteredTool registerLocal({
    required String name,
    required String description,
    required Map<String, dynamic> inputSchema,
    required LocalToolHandler handler,
  }) {
    if (name.isEmpty) throw ArgumentError.value(name, 'name', '不能为空');
    if (description.isEmpty) {
      throw ArgumentError.value(description, 'description', '不能为空');
    }
    final RegisteredTool tool = RegisteredTool(
      name: name,
      pluginId: '__host__',
      description: description,
      inputSchema: inputSchema,
      localHandler: handler,
    );
    _tools[name] = tool;
    return tool;
  }

  /// 注销指定插件的某个工具；[name] 为空时注销该插件的全部工具。
  int unregister(String pluginId, [String? name]) {
    if (name != null && name.isNotEmpty) {
      final RegisteredTool? t = _tools[name];
      if (t != null && t.pluginId == pluginId) {
        _tools.remove(name);
        return 1;
      }
      return 0;
    }
    final List<String> keys = _tools.entries
        .where((MapEntry<String, RegisteredTool> e) => e.value.pluginId == pluginId)
        .map((MapEntry<String, RegisteredTool> e) => e.key)
        .toList();
    for (final String k in keys) {
      _tools.remove(k);
    }
    return keys.length;
  }

  RegisteredTool? get(String name) => _tools[name];

  List<Map<String, dynamic>> toJsonList() =>
      all.map((RegisteredTool t) => t.toJson()).toList(growable: false);

  /// OpenAI function-calling 工具定义。
  List<Map<String, dynamic>> toOpenAITools() =>
      all.map((RegisteredTool t) => t.toOpenAITool()).toList(growable: false);

  /// 把模型返回的函数名还原为注册时的内部工具名（兼容原名与 sanitize 后的名字）。
  String resolveName(String modelName) {
    final RegisteredTool? direct = _tools[modelName];
    if (direct != null) return direct.name;
    for (final RegisteredTool t in _tools.values) {
      if (RegisteredTool.openAiName(t.name) == modelName) return t.name;
    }
    return modelName;
  }

  /// 供模型 system prompt 使用的文本协议清单（不支持 function calling 的模型降级用）。
  String describeForPrompt() {
    if (_tools.isEmpty) return '';
    final StringBuffer sb = StringBuffer()
      ..writeln('你可以使用以下工具。若某个工具能完成任务，输出一行调用指令：')
      ..writeln('<<<TOOL:{"name":"工具名","arguments":{参数对象}}>>>')
      ..writeln('可用工具：');
    for (final RegisteredTool t in all) {
      sb.writeln('- ${t.name}: ${t.description}');
      sb.writeln('  参数 schema: ${t.inputSchema}');
    }
    sb.writeln('每次可输出多行调用指令；工具结果会返回给你；若任务尚未完成请继续输出调用指令，完成后直接给出最终回复。');
    return sb.toString();
  }

  /// 把模型返回的 tool_calls 逐条路由执行。
  Future<List<ToolInvocationResult>> invokeAll(List<ToolCall> calls,
      {CancelToken? cancel}) async {
    final List<ToolInvocationResult> results = <ToolInvocationResult>[];
    for (final ToolCall call in calls) {
      results.add(await invoke(call, cancel: cancel));
    }
    return results;
  }

  /// 执行单条工具调用。
  Future<ToolInvocationResult> invoke(ToolCall call,
      {CancelToken? cancel}) async {
    final RegisteredTool? tool = _tools[call.name];
    if (tool == null) {
      return ToolInvocationResult.fail('未注册的工具: ${call.name}');
    }
    // 本地内置工具：直接在当前进程内执行。
    if (tool.localHandler != null) {
      try {
        final Object? value =
            await tool.localHandler!(call.arguments, cancel: cancel);
        return ToolInvocationResult.success(value);
      } catch (e) {
        return ToolInvocationResult.fail(e.toString());
      }
    }
    if (tool.requiredPermission != null &&
        hasPermission != null &&
        !hasPermission!(tool.pluginId, tool.requiredPermission!)) {
      return ToolInvocationResult.fail('permission denied: ${tool.requiredPermission}');
    }
    if (callTool == null) {
      return ToolInvocationResult.fail('工具调用通道未装配');
    }
    try {
      final Object? result = await callTool!(
        tool.pluginId,
        'tool.invoke',
        <String, dynamic>{'name': call.name, 'arguments': call.arguments},
      );
      if (result is Map) {
        // 插件 SDK 的 tool.invoke 返回 {ok:bool, result|error}。
        final Object? err = result['error'];
        if (result['ok'] == false || err != null) {
          final String msg = err is Map
              ? (err['message']?.toString() ?? 'tool error')
              : (err?.toString() ?? 'tool error');
          return ToolInvocationResult.fail(msg);
        }
        if (result.containsKey('result')) {
          return ToolInvocationResult.success(result['result']);
        }
      }
      return ToolInvocationResult.success(result);
    } catch (e) {
      return ToolInvocationResult.fail(e.toString());
    }
  }

  /// 解析文本协议中的工具调用指令（降级路径）。
  static List<ToolCall> parseTextToolCalls(String text) {
    final List<ToolCall> calls = <ToolCall>[];
    final RegExp re = RegExp(r'<<<TOOL:\s*(\{.*?\})\s*>>>', dotAll: true);
    int idx = 0;
    for (final RegExpMatch m in re.allMatches(text)) {
      try {
        // 直接用 jsonDecode 解析花括号内容。
        final Map<String, dynamic> obj =
            jsonDecode(m.group(1) ?? '') as Map<String, dynamic>;
        final String name = (obj['name'] as String?) ?? '';
        if (name.isEmpty) continue;
        final Object? args = obj['arguments'];
        final Map<String, dynamic> arguments = args is Map
            ? Map<String, dynamic>.from(args)
            : <String, dynamic>{};
        calls.add(ToolCall('text-${idx++}', name, arguments));
      } catch (_) {
        // 单条解析失败不影响其它指令。
      }
    }
    return calls;
  }
}