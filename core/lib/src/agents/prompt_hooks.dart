/// 提示词钩子（Prompt Hooks）。
///
/// 插件通过宿主能力 `prompt.register` 注册一个或多个钩子；Agent 在组装
/// system / user / plan / summary 提示词时依次调用这些钩子，插件可以改写、
/// 追加或前置内容（类似 DSH 插件的 prompt hook）。
///
/// 设计约束：
///  - 只有 manifest 声明且用户授予 `prompt` 权限的插件才能注册/生效；
///  - 钩子按 priority 升序执行（数值越小越先执行），同优先级按名称排序；
///  - 单个钩子报错 / 超时 / 返回非法结果时跳过该钩子，绝不阻断主流程；
///  - 插件卸载或禁用后钩子自动失效（权限不再有效或被显式注销）。

import '../tools/logger.dart';

/// 宿主调用插件方法的回调：返回插件响应的 result 字段。
typedef PromptPluginCaller = Future<Object?> Function(
    String pluginId, String method, Object? params);

class PromptHook {
  final String pluginId;
  final String name;

  /// 作用阶段：system / user / plan / summary，或 '*' 表示全部阶段。
  final String stage;

  /// 数值越小越先执行。
  final int priority;

  const PromptHook({
    required this.pluginId,
    required this.name,
    required this.stage,
    required this.priority,
  });

  bool matches(String target) => stage == '*' || stage == target;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'plugin_id': pluginId,
        'name': name,
        'stage': stage,
        'priority': priority,
        'method': 'prompt.transform',
      };
}

class PromptHookRegistry {
  static const Set<String> allowedStages = <String>{
    'system',
    'user',
    'plan',
    'summary',
    '*',
  };

  final PromptPluginCaller? callPlugin;

  /// 权限判定回调：(pluginId, wirePermission) -> bool。
  final bool Function(String pluginId, String permission)? hasPermission;

  final Logger? logger;

  final Map<String, PromptHook> _hooks = <String, PromptHook>{};

  PromptHookRegistry({this.callPlugin, this.hasPermission, this.logger});

  String _key(String pluginId, String name) => '$pluginId::$name';

  List<PromptHook> get all {
    final List<PromptHook> list = _hooks.values.toList(growable: false);
    list.sort((PromptHook a, PromptHook b) {
      final int c = a.priority.compareTo(b.priority);
      return c != 0 ? c : a.name.compareTo(b.name);
    });
    return list;
  }

  List<Map<String, dynamic>> toJsonList() =>
      all.map((PromptHook h) => h.toJson()).toList(growable: false);

  /// 注册提示词钩子；非法阶段抛 [ArgumentError]，无权限抛 [StateError]。
  PromptHook register({
    required String pluginId,
    required String name,
    String stage = 'system',
    int priority = 0,
  }) {
    if (pluginId.isEmpty) {
      throw ArgumentError.value(pluginId, 'pluginId', '不能为空');
    }
    if (name.isEmpty) throw ArgumentError.value(name, 'name', '不能为空');
    final String normalized = stage.trim().isEmpty ? 'system' : stage.trim();
    if (!allowedStages.contains(normalized)) {
      throw ArgumentError.value(
          stage, 'stage', '仅支持 system / user / plan / summary / *');
    }
    if (hasPermission != null && !hasPermission!(pluginId, 'prompt')) {
      throw StateError('permission denied: prompt');
    }
    final PromptHook hook = PromptHook(
      pluginId: pluginId,
      name: name,
      stage: normalized,
      priority: priority,
    );
    _hooks[_key(pluginId, name)] = hook;
    return hook;
  }

  /// 注销指定钩子；[name] 为空时注销该插件的全部钩子。返回注销数量。
  int unregister(String pluginId, [String? name]) {
    if (name != null && name.isNotEmpty) {
      return _hooks.remove(_key(pluginId, name)) != null ? 1 : 0;
    }
    final List<String> keys = _hooks.entries
        .where((MapEntry<String, PromptHook> e) => e.value.pluginId == pluginId)
        .map((MapEntry<String, PromptHook> e) => e.key)
        .toList(growable: false);
    for (final String k in keys) {
      _hooks.remove(k);
    }
    return keys.length;
  }

  /// 对 [stage] 阶段的提示词依次应用所有匹配钩子，返回最终文本。
  ///
  /// 插件 `prompt.transform` 方法可返回：
  ///  - `{"prompt": "完整替换文本"}`
  ///  - `{"prepend": "前缀"}` / `{"append": "后缀"}`（可同时给出）
  ///  - 纯字符串（视为完整替换）
  /// 返回 null / 空 / 非法结构时保持原文。
  Future<String> apply(
    String stage,
    String text, {
    Map<String, dynamic> context = const <String, dynamic>{},
  }) async {
    if (_hooks.isEmpty || callPlugin == null) return text;
    String out = text;
    for (final PromptHook hook in all) {
      if (!hook.matches(stage)) continue;
      // 插件被禁用/卸载或权限被收回后，旧钩子自动跳过。
      if (hasPermission != null && !hasPermission!(hook.pluginId, 'prompt')) {
        continue;
      }
      try {
        final Object? result = await callPlugin!(hook.pluginId, 'prompt.transform',
            <String, dynamic>{
              'stage': stage,
              'hook': hook.name,
              'prompt': out,
              'context': context,
            });
        out = _merge(out, result);
      } catch (e) {
        logger?.warn('prompt',
            'hook ${hook.pluginId}/${hook.name} failed: ${Logger.redact(e.toString())}');
      }
    }
    return out;
  }

  static String _merge(String original, Object? result) {
    if (result is String) {
      return result.isEmpty ? original : result;
    }
    if (result is Map) {
      final Object? err = result['error'];
      if (err != null && err.toString().isNotEmpty && result['prompt'] == null) {
        return original;
      }
      final Object? full = result['prompt'];
      if (full is String) {
        String merged = full;
        final Object? pre = result['prepend'];
        final Object? app = result['append'];
        if (pre is String && pre.isNotEmpty) merged = '$pre\n\n$merged';
        if (app is String && app.isNotEmpty) merged = '$merged\n\n$app';
        return merged;
      }
      String merged = original;
      final Object? pre = result['prepend'];
      final Object? app = result['append'];
      if (pre is String && pre.isNotEmpty) merged = '$pre\n\n$merged';
      if (app is String && app.isNotEmpty) merged = '$merged\n\n$app';
      return merged;
    }
    return original;
  }
}
