/// 插件生命周期：安装 → 校验 → 授权 → 初始化 → 运行 → 禁用/卸载。
/// 宿主根据 manifest 和用户授权控制权限；插件崩溃不能导致项目/任务状态丢失。

import 'manifest.dart';
import '../security/permission_policy.dart';

enum PluginPhase {
  installed,
  validated,
  authorized,
  initialized,
  running,
  disabled,
  unloaded,
  crashed
}

class PluginState {
  final PluginManifest manifest;
  PluginPhase phase;
  final Set<String> grantedPermissions;
  String? lastError;

  PluginState(this.manifest)
      : phase = PluginPhase.installed,
        grantedPermissions = <String>{};

  bool get isActive =>
      phase == PluginPhase.initialized || phase == PluginPhase.running;
}

class PluginManager {
  final Map<String, PluginState> _plugins = <String, PluginState>{};

  /// 安装并校验 manifest。
  PluginState install(String manifestJson) {
    final PluginManifest manifest = PluginManifest.parse(manifestJson);
    final PluginState state = PluginState(manifest)
      ..phase = PluginPhase.validated;
    _plugins[manifest.id] = state;
    return state;
  }

  /// 用户授权：只授予 manifest 声明且用户明确同意的权限。
  void authorize(String pluginId, Iterable<String> userGranted) {
    final PluginState? s = _plugins[pluginId];
    if (s == null) return;
    final Set<String> declared =
        s.manifest.permissions.map((Permission p) => p.wireName).toSet();
    for (final String g in userGranted) {
      if (declared.contains(g)) s.grantedPermissions.add(g);
    }
    s.phase = PluginPhase.authorized;
  }

  void initialize(String pluginId) {
    final PluginState? s = _plugins[pluginId];
    if (s != null && s.phase == PluginPhase.authorized) {
      s.phase = PluginPhase.initialized;
    }
  }

  void start(String pluginId) {
    final PluginState? s = _plugins[pluginId];
    if (s != null && s.isActive) s.phase = PluginPhase.running;
  }

  void disable(String pluginId) {
    final s = _plugins[pluginId];
    if (s != null) s.phase = PluginPhase.disabled;
  }

  void unload(String pluginId) {
    final s = _plugins[pluginId];
    if (s != null) s.phase = PluginPhase.unloaded;
  }

  /// 崩溃隔离：仅标记该插件，不影响宿主与其它插件。
  void markCrashed(String pluginId, String error) {
    final s = _plugins[pluginId];
    if (s != null) {
      s.phase = PluginPhase.crashed;
      s.lastError = error;
    }
  }

  bool hasPermission(String pluginId, String wirePermission) {
    final s = _plugins[pluginId];
    if (s == null || !s.isActive) return false;
    return s.grantedPermissions.contains(wirePermission);
  }

  PluginState? get(String pluginId) => _plugins[pluginId];

  List<PluginState> get all => _plugins.values.toList(growable: false);
}
