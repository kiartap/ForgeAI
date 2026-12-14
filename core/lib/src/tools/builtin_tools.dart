import 'dart:convert';
import 'dart:io';

import 'package:forgeai_core/forgeai_core.dart';

/// Built-in tools available to all sub agents (2.2 code & project work).
/// Each tool declares its permission; the host gates calls through
/// [PermissionPolicy].
class BuiltinTools {
  static List<Tool> create({required String projectRoot}) => [
        // ---- filesystem:read ----
        ReadFileTool(projectRoot),
        ListFilesTool(projectRoot),
        SearchFilesTool(projectRoot),
        // ---- filesystem:write ----
        WriteFileTool(projectRoot),
        DeleteFileTool(projectRoot),
        // ---- terminal ----
        RunCommandTool(projectRoot),
        // ---- network ----
        HttpGetTool(),
      ];
}

class ReadFileTool implements Tool {
  final String root;
  ReadFileTool(this.root);

  @override
  ToolSpec get spec => ToolSpec(
        name: 'read_file',
        description: 'Read a text file under the project',
        parameters: const {'path': 'relative path'},
        permission: Permission.read,
      );

  @override
  Future<ToolResult> call(Map<String, Object?> args) async {
    final path = _safe(root, args['path']?.toString());
    if (path == null) return const ToolResult.fail('path escapes project root');
    try {
      final content = await File(path).readAsString();
      return ToolResult.ok({'content': content});
    } catch (e) {
      return ToolResult.fail('$e');
    }
  }
}

class ListFilesTool implements Tool {
  final String root;
  ListFilesTool(this.root);

  @override
  ToolSpec get spec => ToolSpec(
        name: 'list_files',
        description: 'List files in a directory under the project',
        parameters: const {'path': 'relative path, defaults to project root'},
        permission: Permission.read,
      );

  @override
  Future<ToolResult> call(Map<String, Object?> args) async {
    final dir = Directory(args['path']?.toString().isNotEmpty == true
        ? _safe(root, args['path']!.toString())!
        : root);
    try {
      final entries = await dir
          .list(followLinks: false)
          .map((e) => e.path)
          .toList()
          .timeout(const Duration(seconds: 10));
      return ToolResult.ok({'entries': entries});
    } catch (e) {
      return ToolResult.fail('$e');
    }
  }
}

class SearchFilesTool implements Tool {
  final String root;
  SearchFilesTool(this.root);

  @override
  ToolSpec get spec => ToolSpec(
        name: 'search_files',
        description: 'Search file contents under the project',
        parameters: const {'pattern': 'substring or regex', 'glob': 'optional file pattern'},
        permission: Permission.read,
      );

  @override
  Future<ToolResult> call(Map<String, Object?> args) async {
    final pattern = args['pattern']?.toString() ?? '';
    if (pattern.isEmpty) return const ToolResult.fail('missing pattern');
    final regex = RegExp(pattern);
    final matches = <String>[];
    await for (final entity in Directory(root).list(recursive: true, followLinks: false)) {
      if (entity is! File) continue;
      try {
        final lines = await entity.readAsLines();
        for (var i = 0; i < lines.length; i++) {
          if (regex.hasMatch(lines[i])) matches.add('${entity.path}:${i + 1}');
        }
      } catch (_) {}
    }
    return ToolResult.ok({'matches': matches.take(200).toList()});
  }
}

class WriteFileTool implements Tool {
  final String root;
  WriteFileTool(this.root);

  @override
  ToolSpec get spec => ToolSpec(
        name: 'write_file',
        description: 'Write content to a file (creates backup)',
        parameters: const {'path': 'relative path', 'content': 'file content'},
        permission: Permission.write,
        risky: true,
      );

  @override
  Future<ToolResult> call(Map<String, Object?> args) async {
    final path = _safe(root, args['path']?.toString());
    if (path == null) return const ToolResult.fail('path escapes project root');
    final content = args['content']?.toString() ?? '';
    try {
      final file = File(path);
      if (file.existsSync()) {
        final backup = File('$path.bak');
        await file.copy(backup.path); // 2.2: backup before AI modification
      }
      await file.parent.create(recursive: true);
      await file.writeAsString(content);
      return ToolResult.ok({'artifact': path, 'written': content.length});
    } catch (e) {
      return ToolResult.fail('$e');
    }
  }
}

class DeleteFileTool implements Tool {
  final String root;
  DeleteFileTool(this.root);

  @override
  ToolSpec get spec => ToolSpec(
        name: 'delete_file',
        description: 'Delete a file under the project',
        parameters: const {'path': 'relative path'},
        permission: Permission.write,
        risky: true,
      );

  @override
  Future<ToolResult> call(Map<String, Object?> args) async {
    final path = _safe(root, args['path']?.toString());
    if (path == null) return const ToolResult.fail('path escapes project root');
    try {
      final file = File(path);
      if (!file.existsSync()) return const ToolResult.fail('file not found');
      await file.delete();
      return ToolResult.ok({'deleted': path});
    } catch (e) {
      return ToolResult.fail('$e');
    }
  }
}

class RunCommandTool implements Tool {
  final String root;
  RunCommandTool(this.root);

  @override
  ToolSpec get spec => ToolSpec(
        name: 'run_command',
        description: 'Execute a shell command inside the project',
        parameters: const {'command': 'shell command'},
        permission: Permission.terminal,
        risky: true,
      );

  @override
  Future<ToolResult> call(Map<String, Object?> args) async {
    final command = args['command']?.toString();
    if (command == null || command.isEmpty) return const ToolResult.fail('missing command');
    try {
      final result = await Process.run(
        Platform.isWindows ? 'cmd' : 'sh',
        Platform.isWindows ? ['/c', command] : ['-c', command],
        workingDirectory: root,
      ).timeout(const Duration(minutes: 5));
      return ToolResult.ok({
        'stdout': result.stdout.toString(),
        'stderr': result.stderr.toString(),
        'exit_code': result.exitCode,
      });
    } catch (e) {
      return ToolResult.fail('$e');
    }
  }
}

class HttpGetTool implements Tool {
  @override
  ToolSpec get spec => ToolSpec(
        name: 'http_get',
        description: 'HTTP GET a URL (network permission required)',
        parameters: const {'url': 'target URL'},
        permission: Permission.network,
      );

  @override
  Future<ToolResult> call(Map<String, Object?> args) async {
    final url = args['url']?.toString();
    if (url == null) return const ToolResult.fail('missing url');
    try {
      final client = HttpClient();
      try {
        final req = await client.getUrl(Uri.parse(url)).timeout(const Duration(seconds: 30));
        final resp = await req.close().timeout(const Duration(seconds: 30));
        final body = await resp.transform(utf8.decoder).join();
        return ToolResult.ok({'status': resp.statusCode, 'body': body.substring(0, body.length.clamp(0, 10000))});
      } finally {
        client.close();
      }
    } catch (e) {
      return ToolResult.fail('$e');
    }
  }
}

/// Resolve [rel] against [root]; null when the result escapes [root].
String? _safe(String root, String? rel) {
  if (rel == null || rel.isEmpty) return null;
  final normalized = root.replaceAll('\\', '/');
  final joined = '$normalized/${rel.replaceAll('\\', '/')}';
  final resolved = _canonical(joined);
  final rootCanonical = _canonical(normalized);
  if (resolved != rootCanonical && !resolved.startsWith('$rootCanonical/')) return null;
  return resolved;
}

String _canonical(String path) {
  final parts = path.split('/');
  final stack = <String>[];
  for (final p in parts) {
    if (p.isEmpty || p == '.') continue;
    if (p == '..') {
      if (stack.isNotEmpty) stack.removeLast();
    } else {
      stack.add(p);
    }
  }
  return stack.join('/');
}