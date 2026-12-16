/// 权限策略：默认最小权限，区分 read/write/network/terminal/model/notification。
/// 对高风险操作要求二次确认。项目路径沙箱在 FileRepository 中执行。

enum Permission {
  read,
  write,
  network,
  terminal,
  model,
  notification,

  /// 修改 AI 提示词：插件通过 prompt.register 注册提示词钩子（类似 DSH 的 prompt hook）。
  prompt,
}

extension PermissionName on Permission {
  String get wireName {
    switch (this) {
      case Permission.read:
        return 'filesystem:read';
      case Permission.write:
        return 'filesystem:write';
      case Permission.network:
        return 'network';
      case Permission.terminal:
        return 'terminal';
      case Permission.model:
        return 'model';
      case Permission.notification:
        return 'notification';
      case Permission.prompt:
        return 'prompt';
    }
  }

  static Permission? fromWire(String s) {
    switch (s) {
      case 'filesystem:read':
      case 'read':
        return Permission.read;
      case 'filesystem:write':
      case 'write':
        return Permission.write;
      case 'network':
        return Permission.network;
      case 'terminal':
        return Permission.terminal;
      case 'model':
        return Permission.model;
      case 'notification':
        return Permission.notification;
      case 'prompt':
      case 'prompt:write':
        return Permission.prompt;
      default:
        return null;
    }
  }
}

class PolicyCheckResult {
  final bool ok;
  final String? error;
  const PolicyCheckResult._({required this.ok, this.error});

  factory PolicyCheckResult.allow() => const PolicyCheckResult._(ok: true);
  factory PolicyCheckResult.deny(String reason) =>
      PolicyCheckResult._(ok: false, error: 'permission_denied: $reason');
}

class Grant {
  final Permission permission;
  final String? scope;
  const Grant(this.permission, {this.scope});
}

/// 权限策略。默认拒绝一切，需显式 grant。
class PermissionPolicy {
  final Set<Permission> _granted = <Permission>{};
  final Map<Permission, Set<String>> _scoped = <Permission, Set<String>>{};

  /// 二次确认回调：返回 true 表示用户确认。
  final bool Function(String path, String op)? confirm;

  PermissionPolicy({this.confirm});

  void grant(Permission permission, {String? scope}) {
    _granted.add(permission);
    if (scope != null) {
      _scoped.putIfAbsent(permission, () => <String>{}).add(scope);
    }
  }

  void revoke(Permission permission) => _granted.remove(permission);

  bool has(Permission permission) => _granted.contains(permission);

  Set<Permission> get granted => Set<Permission>.from(_granted);

  /// 检查某个带权限标记的工具调用是否放行。
  /// [tool] 需具备 `name/description/permission/risky` 语义（见 ToolSpec）。
  PolicyCheckResult check(dynamic tool, Map<String, Object?> args) {
    final Permission permission = tool.permission as Permission;
    if (!_granted.contains(permission)) {
      return PolicyCheckResult.deny(permission.wireName);
    }
    final bool risky = (tool.risky as bool?) ?? false;
    if (risky) {
      final String path = (args['path'] as String?) ?? '';
      final String op =
          (args['op'] as String?) ?? (tool.name as String? ?? 'op');
      final bool ok = confirm?.call(path, op) ?? false;
      if (!ok)
        return PolicyCheckResult.deny('risky operation not confirmed: $op');
    }
    return PolicyCheckResult.allow();
  }

  /// 检查路径是否在允许作用域内（scope 为空表示不额外限制）。
  bool pathAllowed(Permission permission, String path) {
    final Set<String>? scopes = _scoped[permission];
    if (scopes == null || scopes.isEmpty) return true;
    for (final String s in scopes) {
      if (path == s || path.startsWith('$s/') || path.startsWith('$s\\')) {
        return true;
      }
    }
    return false;
  }
}
