/// Example Dart plugin entry point (2.4).
///
/// Plugins do NOT touch host internals directly. They speak JSON-RPC 2.0 to
/// the host bridge over stdio. The host enforces the permissions declared in
/// manifest.json. This first version only loads Dart plugins; the entry module
/// is compiled as a plugin module by the host.
library;

import 'dart:convert';
import 'dart:io';

/// What this plugin exposes to the host:
/// - tool.greet : takes {"name": "..."} and returns a greeting string.
/// - notification: on enable it announces itself via the notification method.
void main() {
  // Register our tool with the host.
  final register = jsonEncode({
    'jsonrpc': '2.0',
    'id': 1,
    'method': 'tools.register',
    'params': {
      'name': 'greet',
      'description': 'Greet someone by name',
      'parameters': {'name': 'string'},
    },
  });
  stdout.writeln(register);

  // Announce readiness.
  final ready = jsonEncode({
    'jsonrpc': '2.0',
    'method': 'notification',
    'params': {'event': 'plugin.enabled', 'plugin': 'com.forgeai.example.hello'},
  });
  stdout.writeln(ready);

  // Main loop: respond to tool.call requests from the host.
  stdin.transform(utf8.decoder).transform(const LineSplitter()).listen((line) async {
    final Map<String, Object?> msg;
    try {
      msg = jsonDecode(line) as Map<String, Object?>;
    } catch (_) {
      return;
    }
    if (msg['method'] == 'tool.call') {
      final params = (msg['params'] as Map? ?? const {});
      final args = params['arguments'] as Map? ?? const {};
      final name = args['name']?.toString() ?? 'world';
      final reply = jsonEncode({
        'jsonrpc': '2.0',
        'id': msg['id'],
        'result': {'greeting': 'Hello, $name! from Hello Plugin'},
      });
      stdout.writeln(reply);
    }
  });
}