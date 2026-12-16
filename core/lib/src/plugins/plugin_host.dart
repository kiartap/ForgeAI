/// 宿主能力中心。
///
/// 定义插件可调用的宿主方法目录，并把它们注册进每个插件专属的 [PluginBridge]。
/// 方法按权限放行：权限来自插件 manifest 声明并经用户授权；未声明/未授权的能力
/// 由桥返回 -32003。所有文件操作复用 Workspace（路径沙箱 + 版本快照 + 二次确认），
/// 模型调用复用 ModelManager，终端复用 ShellCommand，不绕开既有安全边界。

import 'dart:io';

import '../agents/prompt_hooks.dart';
import '../models/model_manager.dart';
import '../terminal/terminal_shell.dart';
import '../tools/logger.dart';
import '../workspace/workspace.dart';
import 'agent_tool_registry.dart';
import 'plugin.dart';
import 'plugin_bridge.dart';

/// 一项宿主能力：方法名、所需权限（null 表示无需权限）、说明。
class HostCapability {
  final String method;
  final String? permission;
  final String description;

  const HostCapability(this.method, this.permission, this.description);

  Map<String, dynamic> toJson() => <String, dynamic>{
        'method': method,
        'permission': permission,
        'description': description,
      };
}

/// 插件通知：插件主动推送给宿主的事件（日志、进度、结果摘要）。
class PluginNotification {
  final String pluginId;
  final String method;
  final Object? params;
  final DateTime at;

  PluginNotification({
    required this.pluginId,
    required this.method,
    this.params,
    required this.at,
  });

  Map<String, dynamic> toJson() => <String, dynamic>{
        'plugin_id': pluginId,
        'method': method,
        'params': params,
        'at': at.toIso8601String(),
      };
}

class PluginHost {
  final PluginManager manager;
  final ModelManager models;
  final Logger logger;

  /// 当前工作区（插件的文件类能力在此沙箱内执行）。
  final Workspace? Function() workspaceFor;

  /// 插件主动通知的接收回调（Web 层可推送到消息总线 / SSE）。
  final void Function(PluginNotification notification)? onNotification;

  /// 危险操作（覆盖 / 删除 / 批量替换）的确认回调。
  final Future<bool> Function(String path, String op)? confirm;

  /// 插件工具注册中心：插件通过 tool.register 把工具登记到这里供 Agent 调用。
  final AgentToolRegistry? toolRegistry;

  /// 提示词钩子注册中心：插件通过 prompt.register 改写/追加 AI 提示词。
  final PromptHookRegistry? promptHooks;

  PluginHost({
    required this.manager,
    required this.models,
    required this.logger,
    required this.workspaceFor,
    this.onNotification,
    this.confirm,
    this.toolRegistry,
    this.promptHooks,
  });

  /// 宿主能力目录（供插件发现与外部查询）。
  static const List<HostCapability> catalog = <HostCapability>[
    HostCapability('host.capabilities', null, '列出宿主暴露的全部能力'),
    HostCapability('host.echo', null, '连通性自检，原样返回参数'),
    HostCapability('fs.list', 'filesystem:read', '列出项目内目录内容'),
    HostCapability('fs.read', 'filesystem:read', '读取项目内文本文件'),
    HostCapability('fs.search', 'filesystem:read', '在项目内搜索文本'),
    HostCapability('fs.history', 'filesystem:read', '查看文件版本历史'),
    HostCapability('fs.diff', 'filesystem:read', '计算两段文本差异'),
    HostCapability('fs.create', 'filesystem:write', '新建文件'),
    HostCapability('fs.write', 'filesystem:write', '写文件（覆盖需确认）'),
    HostCapability('fs.delete', 'filesystem:write', '删除文件（需确认）'),
    HostCapability('fs.rename', 'filesystem:write', '重命名 / 移动文件'),
    HostCapability('fs.undo', 'filesystem:write', '撤销文件最近一次修改'),
    HostCapability('model.complete', 'model', '调用已配置的 OpenAI 兼容模型补全'),
    HostCapability('terminal.run', 'terminal', '在项目目录执行命令（需确认）'),
    HostCapability('notify.emit', 'notification', '向宿主推送一条通知'),
    HostCapability('tool.register', null, '向主控 Agent 注册一个可被调用的插件工具'),
    HostCapability('tool.unregister', null, '注销本插件注册的工具'),
    HostCapability('tool.list', null, '列出当前所有已注册的插件工具'),
    HostCapability(
        'prompt.register', 'prompt', '注册 AI 提示词钩子（system/user/plan/summary）'),
    HostCapability('prompt.unregister', 'prompt', '注销本插件注册的提示词钩子'),
    HostCapability('prompt.list', null, '列出当前所有提示词钩子'),
  ];

  List<Map<String, dynamic>> capabilitiesJson() =>
      catalog.map((HostCapability c) => c.toJson()).toList(growable: false);

  /// 为该插件创建一个已注册全部能力的桥。
  PluginBridge createBridge(String pluginId) {
    final PluginBridge bridge = PluginBridge(
      plugins: manager,
      pluginId: pluginId,
      logger: logger,
    );

    bridge.registerHandler(
        'host.capabilities', null, (_) async => capabilitiesJson());
    bridge.registerHandler(
        'host.echo', null, (Object? p) async => p ?? <String, dynamic>{});

    // ---- 文件：读类 ----
    bridge.registerHandler('fs.list', 'filesystem:read', (Object? p) async {
      final Map<String, dynamic> a = _args(p);
      final Workspace ws = _workspace();
      final String rel = (a['path'] as String?) ?? '';
      final List<Map<String, dynamic>> items =
          ws.repo.list(rel).map((FileSystemEntity e) {
        final bool isDir = e is Directory;
        return <String, dynamic>{
          'path': e.path.replaceAll('\\', '/'),
          'name': _baseName(e.path),
          'is_dir': isDir,
        };
      }).toList(growable: false);
      return <String, dynamic>{'items': items, 'count': items.length};
    });

    bridge.registerHandler('fs.read', 'filesystem:read', (Object? p) async {
      final Map<String, dynamic> a = _args(p);
      final String path = _requireString(a, 'path');
      final String content = _workspace().repo.read(path);
      return <String, dynamic>{
        'path': path,
        'content': content,
        'bytes': content.length
      };
    });

    bridge.registerHandler('fs.search', 'filesystem:read', (Object? p) async {
      final Map<String, dynamic> a = _args(p);
      final String query = _requireString(a, 'query');
      final int max = (a['max_results'] as num?)?.toInt() ?? 200;
      final List<String> hits =
          _workspace().repo.search(query, maxResults: max);
      return <String, dynamic>{
        'query': query,
        'hits': hits,
        'count': hits.length
      };
    });

    bridge.registerHandler('fs.history', 'filesystem:read', (Object? p) async {
      final Map<String, dynamic> a = _args(p);
      return <String, dynamic>{
        'versions': _workspace().history(_requireString(a, 'path'))
      };
    });

    bridge.registerHandler('fs.diff', 'filesystem:read', (Object? p) async {
      final Map<String, dynamic> a = _args(p);
      final String before = (a['before'] as String?) ?? '';
      final String after = (a['after'] as String?) ?? '';
      return <String, dynamic>{'diff': _workspace().diffText(before, after)};
    });

    // ---- 文件：写类 ----
    bridge.registerHandler('fs.create', 'filesystem:write', (Object? p) async {
      final Map<String, dynamic> a = _args(p);
      final String path = _requireString(a, 'path');
      final String content = (a['content'] as String?) ?? '';
      return _workspace().createFile(path, content);
    });

    bridge.registerHandler('fs.write', 'filesystem:write', (Object? p) async {
      final Map<String, dynamic> a = _args(p);
      final String path = _requireString(a, 'path');
      final String content = (a['content'] as String?) ?? '';
      final String reason = (a['reason'] as String?) ?? 'plugin-edit';
      // 覆盖是否放行交给 Workspace 的 requestConfirm（宿主注入）判断；
      // 未注入确认回调时 Workspace 会拒绝覆盖，安全默认。
      final Map<String, dynamic> r =
          await _workspace().writeFile(path, content, reason: reason);
      return <String, dynamic>{
        'path': r['path'],
        'written': r['written'],
        'diff': r['diff'],
      };
    });

    bridge.registerHandler('fs.delete', 'filesystem:write', (Object? p) async {
      final Map<String, dynamic> a = _args(p);
      return _workspace().deleteFile(_requireString(a, 'path'));
    });

    bridge.registerHandler('fs.rename', 'filesystem:write', (Object? p) async {
      final Map<String, dynamic> a = _args(p);
      final String from = _requireString(a, 'from');
      final String to = _requireString(a, 'to');
      _workspace().repo.rename(from, to);
      return <String, dynamic>{'from': from, 'to': to, 'renamed': true};
    });

    bridge.registerHandler('fs.undo', 'filesystem:write', (Object? p) async {
      final Map<String, dynamic> a = _args(p);
      final String path = _requireString(a, 'path');
      final String? restored = _workspace().undo(path);
      return <String, dynamic>{
        'path': path,
        'restored': restored != null,
        'content': restored
      };
    });

    // ---- 模型 ----
    bridge.registerHandler('model.complete', 'model', (Object? p) async {
      final Map<String, dynamic> a = _args(p);
      final String prompt = _requireString(a, 'prompt');
      String configId = (a['config_id'] as String?) ?? '';
      if (configId.isEmpty) {
        if (models.all.isEmpty) {
          throw PluginRpcException(-32004, '未配置任何模型');
        }
        configId = models.all.first.id;
      }
      final String text = await models.complete(
        configId,
        prompt,
        systemPrompt: a['system_prompt'] as String?,
      );
      return <String, dynamic>{'text': text, 'config_id': configId};
    });

    // ---- 终端 ----
    bridge.registerHandler('terminal.run', 'terminal', (Object? p) async {
      final Map<String, dynamic> a = _args(p);
      final String command = _requireString(a, 'command');
      // 高风险操作：宿主注入了确认回调时必须先确认。
      if (confirm != null && !(await confirm!(command, 'terminal'))) {
        throw PluginRpcException(-32003, 'terminal command not confirmed');
      }
      final Workspace ws = _workspace();
      final List<String> parts = ShellCommand.forCommand(command);
      final ProcessResult result = await Process.run(
        parts.first,
        parts.skip(1).toList(),
        workingDirectory: ws.project.rootPath,
      );
      return <String, dynamic>{
        'stdout': result.stdout.toString(),
        'stderr': result.stderr.toString(),
        'exit_code': result.exitCode,
      };
    });

    // ---- 通知 ----
    bridge.registerHandler('notify.emit', 'notification', (Object? p) async {
      final Map<String, dynamic> a = _args(p);
      final String method = (a['method'] as String?) ?? 'log';
      onNotification?.call(PluginNotification(
        pluginId: pluginId,
        method: method,
        params: a['params'],
        at: DateTime.now(),
      ));
      return <String, dynamic>{'emitted': true};
    });

    // ---- 插件工具注册（供主控 Agent 通过 function calling 调用） ----
    bridge.registerHandler('tool.register', null, (Object? p) async {
      final Map<String, dynamic> a = _args(p);
      if (toolRegistry == null) {
        throw PluginRpcException(-32005, '工具注册中心未装配');
      }
      final String name = _requireString(a, 'name');
      final String description = _requireString(a, 'description');
      final Map<String, dynamic> schema = a['input_schema'] is Map
          ? Map<String, dynamic>.from(a['input_schema'] as Map)
          : <String, dynamic>{
              'type': 'object',
              'properties': <String, dynamic>{},
            };
      final String? permission = a['permission'] as String?;
      try {
        final RegisteredTool tool = toolRegistry!.register(
          pluginId: pluginId,
          name: name,
          description: description,
          inputSchema: schema,
          requiredPermission: permission,
        );
        return <String, dynamic>{'registered': true, 'tool': tool.toJson()};
      } on StateError catch (e) {
        throw PluginRpcException(-32003, e.message);
      } on ArgumentError catch (e) {
        throw PluginRpcException(-32602, e.message);
      }
    });

    bridge.registerHandler('tool.unregister', null, (Object? p) async {
      final Map<String, dynamic> a = _args(p);
      if (toolRegistry == null) {
        throw PluginRpcException(-32005, '工具注册中心未装配');
      }
      final int removed = toolRegistry!.unregister(
        pluginId,
        a['name'] as String?,
      );
      return <String, dynamic>{'unregistered': removed};
    });

    bridge.registerHandler('tool.list', null, (Object? p) async {
      final List<Map<String, dynamic>> tools =
          toolRegistry?.toJsonList() ?? <Map<String, dynamic>>[];
      return <String, dynamic>{'tools': tools, 'count': tools.length};
    });

    // ---- 提示词钩子（插件改写 AI 提示词，类似 DSH prompt hook） ----
    bridge.registerHandler('prompt.register', 'prompt', (Object? p) async {
      final Map<String, dynamic> a = _args(p);
      if (promptHooks == null) {
        throw PluginRpcException(-32005, '提示词钩子注册中心未装配');
      }
      final String name = _requireString(a, 'name');
      final String stage = (a['stage'] as String?) ?? 'system';
      final int priority = (a['priority'] as num?)?.toInt() ?? 0;
      try {
        final PromptHook hook = promptHooks!.register(
          pluginId: pluginId,
          name: name,
          stage: stage,
          priority: priority,
        );
        return <String, dynamic>{'registered': true, 'hook': hook.toJson()};
      } on StateError catch (e) {
        throw PluginRpcException(-32003, e.message);
      } on ArgumentError catch (e) {
        throw PluginRpcException(-32602, e.message);
      }
    });

    bridge.registerHandler('prompt.unregister', 'prompt', (Object? p) async {
      final Map<String, dynamic> a = _args(p);
      if (promptHooks == null) {
        throw PluginRpcException(-32005, '提示词钩子注册中心未装配');
      }
      final int removed =
          promptHooks!.unregister(pluginId, a['name'] as String?);
      return <String, dynamic>{'unregistered': removed};
    });

    bridge.registerHandler('prompt.list', null, (Object? p) async {
      final List<Map<String, dynamic>> hooks =
          promptHooks?.toJsonList() ?? <Map<String, dynamic>>[];
      return <String, dynamic>{'hooks': hooks, 'count': hooks.length};
    });

    return bridge;
  }

  Workspace _workspace() {
    final Workspace? ws = workspaceFor();
    if (ws == null) throw PluginRpcException(-32005, '没有可用的工作区');
    return ws;
  }

  static Map<String, dynamic> _args(Object? p) =>
      p is Map ? Map<String, dynamic>.from(p) : <String, dynamic>{};

  static String _requireString(Map<String, dynamic> args, String key) {
    final Object? v = args[key];
    if (v == null || v.toString().isEmpty) {
      throw PluginRpcException(-32602, '缺少参数: $key');
    }
    return v.toString();
  }

  static String _baseName(String path) {
    final String normalized = path.replaceAll('\\', '/');
    final int idx = normalized.lastIndexOf('/');
    return idx >= 0 ? normalized.substring(idx + 1) : normalized;
  }
}
