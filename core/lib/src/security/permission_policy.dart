/// Permission gate between agents/plugins and host capabilities.
library;

import '../agents/tool.dart';

class PermissionPolicy {
  final Set<Permission> _granted = {};
  final Set<String> _approvedRisky = {};
  final bool Function(String path, String operation) _confirmCallback;

  /// [_confirmCallback] is invoked for risky operations; it must return
  /// synchronously true to allow. The host wires this to a user dialog.
  PermissionPolicy({bool Function(String path, String operation)? confirm})
      : _confirmCallback = confirm ?? ((_, __) => false);

  void grant(Permission p) => _granted.add(p);
  void revoke(Permission p) => _granted.remove(p);
  bool has(Permission p) => _granted.contains(p);

  /// Check a tool call. Returns a ToolResult with an error when denied.
  ToolResult? check(Tool tool, Map<String, Object?> args) {
    final spec = tool.spec;
    if (!_granted.contains(spec.permission)) {
      return ToolResult.fail('permission_denied: ${spec.permission.name}');
    }
    if (spec.risky) {
      final key = '${spec.name}:${args['path'] ?? args['command'] ?? ''}';
      if (_approvedRisky.contains(key)) return null;
      final allow = _confirmCallback(args['path']?.toString() ?? args['command']?.toString() ?? '', spec.name);
      if (!allow) return const ToolResult.fail('user_rejected: risky operation');
      _approvedRisky.add(key);
    }
    return null;
  }

  void resetApprovals() => _approvedRisky.clear();
}
