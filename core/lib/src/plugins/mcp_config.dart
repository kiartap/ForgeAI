import 'dart:convert';
import 'dart:io';

import '../tools/logger.dart';
import 'mcp_client.dart';

/// MCP 配置存储：数据目录下的 `mcp.json`。
///
/// 支持两种写法（都为 JSON）：
/// ```json
/// [ { "name": "fs", "command": "npx", "args": ["-y", "@modelcontextprotocol/server-filesystem", "/tmp"] } ]
/// ```
/// 或
/// ```json
/// { "servers": [ { "name": "fs", "command": "npx", "args": [...] } ] }
/// ```
class McpConfigStore {
  McpConfigStore(this.filePath, {Logger? logger}) : logger = logger ?? Logger();

  /// `mcp.json` 的绝对路径。
  final String filePath;
  final Logger logger;

  File get file => File(filePath);

  /// 读取配置；文件不存在或格式错误时返回空列表（不抛异常，避免拖垮启动）。
  List<McpServerConfig> load() {
    try {
      if (!file.existsSync()) return const <McpServerConfig>[];
      final Object? decoded =
          jsonDecode(file.readAsStringSync(encoding: utf8));
      Object? rawList;
      if (decoded is List) {
        rawList = decoded;
      } else if (decoded is Map) {
        rawList = decoded['servers'] ?? decoded['mcpServers'];
      }
      if (rawList is! List) return const <McpServerConfig>[];
      final List<McpServerConfig> out = <McpServerConfig>[];
      for (final Object? raw in rawList) {
        final McpServerConfig? cfg = McpServerConfig.fromJson(raw);
        if (cfg != null) out.add(cfg);
      }
      return out;
    } catch (e) {
      logger.warn('mcp', '读取 $filePath 失败: ${Logger.redact(e.toString())}');
      return const <McpServerConfig>[];
    }
  }

  /// 写入配置（自动建目录）。
  Future<void> save(List<McpServerConfig> configs) async {
    final File f = file;
    await f.parent.create(recursive: true);
    await f.writeAsString(
      const JsonEncoder.withIndent('  ')
          .convert(configs.map((McpServerConfig c) => c.toJson()).toList()),
      encoding: utf8,
    );
  }
}
