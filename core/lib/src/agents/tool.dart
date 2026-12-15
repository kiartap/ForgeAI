/// 工具接口与权限标记。

import '../security/permission_policy.dart';

class ToolSpec {
  final String name;
  final String description;
  final Permission permission;
  final bool risky;

  const ToolSpec({
    required this.name,
    required this.description,
    required this.permission,
    this.risky = false,
  });
}

abstract class Tool {
  ToolSpec get spec;
  Future<ToolResult> call(Map<String, Object?> args);
}

class ToolResult {
  final bool ok;
  final Object? value;
  final String? error;

  const ToolResult._({required this.ok, this.value, this.error});

  factory ToolResult.ok(Object? value) =>
      ToolResult._(ok: true, value: value);
  factory ToolResult.fail(String error) =>
      ToolResult._(ok: false, error: error);
}
