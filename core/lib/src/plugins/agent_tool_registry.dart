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
    if (pluginId.isEmpty)
      throw ArgumentError.value(pluginId, 'pluginId', '不能为空');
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
      inputSchema: inputSchema ??
          <String, dynamic>{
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
    String owner = '__host__',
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
      pluginId: owner,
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
        .where((MapEntry<String, RegisteredTool> e) =>
            e.value.pluginId == pluginId)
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

  /// 工具披露档位（对标 dsh 的 minimal / standard / full 模式）：
  ///  - `minimal`：只给必须的几个工具，说明也不塞，用来测模型本身的实力；
  ///  - `standard`：按任务挑相关工具（默认）；
  ///  - `full`：全量 schema，一个都不省。
  String toolMode = 'standard';

  static const List<String> toolModes = <String>['minimal', 'standard', 'full'];

  /// minimal 档下保留的工具：能读、能写、能看目录、能执行，别的都不给。
  static const List<String> minimalToolNames = <String>[
    'fs.list',
    'fs.read',
    'fs.write',
    'fs.patch',
    'terminal.run',
  ];

  /// 按当前档位决定这次下发哪些工具。
  List<RegisteredTool> toolsForTask(String taskText) {
    if (toolMode == 'full') return all;
    if (toolMode == 'minimal') {
      final List<RegisteredTool> out = <RegisteredTool>[];
      for (final String n in minimalToolNames) {
        final RegisteredTool? t = _tools[n];
        if (t != null) out.add(t);
      }
      return out;
    }
    return selectForTask(taskText);
  }

  /// 一定给全量 schema 的基础工具：读写、检索、执行。
  static const List<String> coreToolNames = <String>[
    'fs.list',
    'fs.read',
    'fs.search',
    'fs.create',
    'fs.write',
    'fs.patch',
    'terminal.run',
  ];

  /// 中文意图 → 工具：中文任务描述里不会出现工具名的英文片段，靠这张表补。
  static const Map<String, List<String>> _intentHints =
      <String, List<String>>{
    'shot.page': <String>['截图', '截图看', '看看效果', '预览', '长什么样', '页面效果'],
    'env.list': <String>['环境', '有什么命令', '缺什么', '版本'],
    'env.install': <String>['安装', '装一下', '装上', '依赖', '没有', '缺'],
    'env.record': <String>['登记', '记一下', '记录', '装过', '环境记录'],
    'skill.list': <String>['技能', '流程', '规范', '规矩'],
    'skill.read': <String>['技能', '流程', '规范'],
    'skill.save': <String>['记住', '写成技能', '规范', '流程'],
    'mcp.list': <String>['mcp', '接工具'],
    'mcp.add': <String>['mcp', '接一个', '接工具'],
    'mcp.remove': <String>['mcp'],
    'self.status': <String>['你自己', '有什么能力', '有什么工具'],
    'fs.delete': <String>['删除', '删掉', '删了'],
    'fs.create': <String>['新建', '创建', '加一个文件'],
    'fs.patch': <String>['修改', '改一下', '改成', '替换', '修掉', '调整'],
    'img.view': <String>[
      '图片', '看图', '看一下图', '这张图', '截图', '设计稿', '海报',
      '界面', '颜色', '照片', 'image', 'png', 'jpg', 'jpeg', 'webp',
    ],
    'terminal.run': <String>['运行', '执行', '命令', '跑一下', '构建', '编译', '测试'],
  };

  /// 按任务文本挑选本次要展开 schema 的工具（选择性披露）。
  ///
  /// 参照 DSH 社区的实测结论：每多塞一个工具说明，模型就多花一份注意力在
  /// "工具有哪些"上，真正推理的预算被挤掉。所以只展开任务真正可能用到的，
  /// 其余工具只在提示词里留名字——名字够用，模型照样能按名调用。
  List<RegisteredTool> selectForTask(String taskText, {int maxTools = 8}) {
    final String text = taskText.toLowerCase();
    final List<RegisteredTool> picked = <RegisteredTool>[];
    for (final String name in coreToolNames) {
      final RegisteredTool? t = _tools[name];
      if (t != null) picked.add(t);
    }
    final List<RegisteredTool> rest = <RegisteredTool>[];
    for (final RegisteredTool t in all) {
      if (picked.any((RegisteredTool p) => p.name == t.name)) continue;
      rest.add(t);
    }
    // 关键词命中：工具名按 . 分段，任意一段在任务文本里出现就算相关。
    final List<int> scores = rest.map((RegisteredTool t) {
      int score = 0;
      final String name = t.name.toLowerCase();
      for (final String part in name.split(RegExp(r'[._-]'))) {
        if (part.length >= 3 && text.contains(part)) score += 3;
      }
      if (text.contains(name)) score += 5;
      final String desc = t.description.toLowerCase();
      for (final String part in desc.split(RegExp(r'[^a-z0-9\u4e00-\u9fa5]+'))) {
        if (part.length >= 2 && text.contains(part)) score += 1;
      }
      for (final String hint in _intentHints[name] ?? const <String>[]) {
        if (text.contains(hint)) score += 4;
      }
      return score;
    }).toList();
    final List<int> order = List<int>.generate(rest.length, (int i) => i)
      ..sort((int a, int b) => scores[b].compareTo(scores[a]));
    for (final int i in order) {
      if (picked.length >= maxTools) break;
      if (scores[i] <= 0) break;
      picked.add(rest[i]);
    }
    return picked;
  }

  /// 未展开 schema 的工具名清单（一行，给模型"知道有这个能力"的索引）。
  String omittedToolNames(String taskText, {int maxTools = 8}) {
    final List<String> shown = selectForTask(taskText, maxTools: maxTools)
        .map((RegisteredTool t) => t.name)
        .toList();
    final List<String> rest = all
        .map((RegisteredTool t) => t.name)
        .where((String n) => !shown.contains(n))
        .toList();
    if (rest.isEmpty) return '';
    return rest.join('、');
  }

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
    // 参数 JSON 断在半截 = 这次输出被长度上限截断。绝不能按空参数去执行，
    // 否则表现就是"模型总忘记写 path"（其实是参数没传完）。
    if (call.argumentsBroken) {
      final String raw = call.rawArguments;
      final String tail =
          raw.length > 120 ? raw.substring(raw.length - 120) : raw;
      return ToolInvocationResult.fail(
          '这次工具调用没有执行：arguments 不是完整 JSON（收到 ${raw.length} 字符，'
          '结尾是「…$tail」），说明上一条输出被长度上限截断，参数丢失。\n'
          '不要原样重试。需要写长文件时拆开：先用 fs.write 写一个短骨架，'
          '再用 terminal.run 执行 `cat >> 文件路径 <<\'EOF\'` 追加后续段落；'
          '单次 content 控制在 6000 字以内。');
    }
    // 模型经常把 path 写成 file_path / file / filename，或干脆漏掉：
    // 先做别名归一与结构展开，仍然缺参时给出可直接照抄的重试提示。
    final Map<String, dynamic> args = _normalizeArguments(tool, call.arguments);
    final String? missing = _missingRequired(tool, args);
    if (missing != null) {
      return ToolInvocationResult.fail(_missingMessage(tool, missing, args));
    }
    // 本地内置工具：直接在当前进程内执行。
    if (tool.localHandler != null) {
      try {
        final Object? value = await tool.localHandler!(args, cancel: cancel);
        return ToolInvocationResult.success(value);
      } catch (e) {
        return ToolInvocationResult.fail(e.toString());
      }
    }
    if (tool.requiredPermission != null &&
        hasPermission != null &&
        !hasPermission!(tool.pluginId, tool.requiredPermission!)) {
      return ToolInvocationResult.fail(
          'permission denied: ${tool.requiredPermission}');
    }
    if (callTool == null) {
      return ToolInvocationResult.fail('工具调用通道未装配');
    }
    try {
      final Object? result = await callTool!(
        tool.pluginId,
        'tool.invoke',
        <String, dynamic>{'name': call.name, 'arguments': args},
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

  /// 常见参数别名：模型习惯写 file_path / filename / target，统一映射到 schema 名。
  static const Map<String, List<String>> _argAliases = <String, List<String>>{
    'path': <String>[
      'file_path',
      'filepath',
      'filePath',
      'file',
      'filename',
      'file_name',
      'target',
      'target_path',
      'targetPath',
      'name',
      'dir',
      'directory',
    ],
    'content': <String>['text', 'body', 'data', 'contents', 'value'],
    'command': <String>['cmd', 'shell', 'script'],
    'query': <String>['q', 'keyword', 'keywords', 'pattern'],
  };

  /// 参数归一：解开「包在外层」的参数，再按别名补齐 schema 声明的必填项。
  Map<String, dynamic> _normalizeArguments(
      RegisteredTool tool, Map<String, dynamic> raw) {
    Map<String, dynamic> out = Map<String, dynamic>.from(raw);
    // 形如 {"arguments": {...}} 或 {"fs_write": {...}} 的整层包裹。
    if (out.length == 1) {
      final String only = out.keys.first;
      final Object? inner = out[only];
      if (inner is Map &&
          (only == 'arguments' ||
              only == 'args' ||
              only == 'parameters' ||
              only == tool.name ||
              only == RegisteredTool.openAiName(tool.name))) {
        out = Map<String, dynamic>.from(inner);
      }
    }
    final Object? props = tool.inputSchema['properties'];
    final Iterable<String> keys =
        props is Map ? props.keys.map((Object? k) => k.toString()) : out.keys;
    for (final String key in keys) {
      if (_filled(out[key])) continue;
      for (final String alias in _argAliases[key] ?? const <String>[]) {
        if (_filled(out[alias])) {
          out[key] = out[alias];
          break;
        }
      }
      // 模型偶发把 path 写成 {"path": {"file": "..."}} 这种一层嵌套。
      final Object? v = out[key];
      if (v is Map && v.length == 1 && v.values.first is String) {
        out[key] = v.values.first;
      }
    }
    // path 常见脏值：前后空白、`./` 前缀、包了一层反引号或引号。
    final Object? p = out['path'];
    if (p is String) {
      String s = p.trim();
      if (s.length >= 2 &&
          ((s.startsWith('`') && s.endsWith('`')) ||
              (s.startsWith('"') && s.endsWith('"')))) {
        s = s.substring(1, s.length - 1).trim();
      }
      while (s.startsWith('./')) {
        s = s.substring(2);
      }
      out['path'] = s;
    }
    return out;
  }

  static bool _filled(Object? v) =>
      v != null && !(v is String && v.trim().isEmpty);

  String? _missingRequired(RegisteredTool tool, Map<String, dynamic> args) {
    final Object? required = tool.inputSchema['required'];
    if (required is! List) return null;
    if (tool.localHandler == null) return null;
    for (final Object? k in required) {
      final String key = k.toString();
      if (!_filled(args[key])) return key;
    }
    return null;
  }

  /// 缺参提示：给出工具名、收到的参数键、以及可直接照抄的参数示例。
  String _missingMessage(
      RegisteredTool tool, String missing, Map<String, dynamic> args) {
    final StringBuffer sb = StringBuffer()
      ..write('缺少必填参数 "$missing"（本次只收到：')
      ..write(args.keys.isEmpty ? '无参数' : args.keys.join(', '))
      ..write('）。请重新调用 ${tool.name}，参数需为对象并同时包含 ');
    final Object? required = tool.inputSchema['required'];
    final List<String> need = required is List
        ? required.map((Object? k) => k.toString()).toList()
        : <String>[missing];
    sb.write(need.map((String k) => '"$k"').join(' 与 '));
    sb.write('。示例：${jsonEncode(_exampleArgs(tool, need))}');
    return sb.toString();
  }

  Map<String, dynamic> _exampleArgs(RegisteredTool tool, List<String> need) {
    final Object? props = tool.inputSchema['properties'];
    final Map<String, dynamic> out = <String, dynamic>{};
    for (final String k in need) {
      String sample = '<$k>';
      if (props is Map && props[k] is Map) {
        final Map<dynamic, dynamic> p = props[k] as Map;
        final Object? ex = p['example'] ?? p['examples'];
        if (ex is String) {
          sample = ex;
        } else if (k == 'path') {
          sample = 'src/example.dart';
        } else if (k == 'content') {
          sample = '文件完整内容';
        } else if (k == 'command') {
          sample = 'ls -al';
        } else if (k == 'query') {
          sample = '关键词';
        }
      }
      out[k] = sample;
    }
    return out;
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
        final Map<String, dynamic> arguments =
            args is Map ? Map<String, dynamic>.from(args) : <String, dynamic>{};
        calls.add(ToolCall('text-${idx++}', name, arguments));
      } catch (_) {
        // 单条解析失败不影响其它指令。
      }
    }
    return calls;
  }
}
