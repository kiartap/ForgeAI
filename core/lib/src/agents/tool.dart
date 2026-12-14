/// Tool interface exposed to agents (and to plugins via JSON-RPC bridge).
library;

enum Permission { read, write, network, terminal, model, notification }

class ToolSpec {
  final String name;
  final String description;
  final Map<String, Object?> parameters;
  final Permission permission;
  final bool risky;

  const ToolSpec({
    required this.name,
    required this.description,
    this.parameters = const {},
    required this.permission,
    this.risky = false,
  });
}

class ToolResult {
  final bool ok;
  final Object? data;
  final String? error;

  const ToolResult.ok(this.data) : ok = true, error = null;
  const ToolResult.fail(this.error) : ok = false, data = null;
}

abstract class Tool {
  ToolSpec get spec;
  Future<ToolResult> call(Map<String, Object?> args);
}

class ToolRegistry {
  final Map<String, Tool> _tools = {};

  void register(Tool tool) => _tools[tool.spec.name] = tool;

  void unregister(String name) => _tools.remove(name);

  Tool? lookup(String name) => _tools[name];

  List<ToolSpec> get specs => _tools.values.map((t) => t.spec).toList();

  List<String> get names => _tools.keys.toList();
}
