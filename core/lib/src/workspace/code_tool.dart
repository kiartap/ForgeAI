/// 代码编写工具：把模型输出解析成文件操作并落到工作区。
///
/// 约定模型输出格式（兼容常见 LLM 代码块习惯）：
///   ```path/to/file.dart
///   文件内容...
///   ```
/// 也支持显式标记：
///   <<<FILE: path/to/file.dart
///   文件内容...
///   END_FILE>>>
/// 没有文件块时，若任务上下文指定了 target_path，则把整段输出写入该文件。

import 'dart:convert';

import '../project/file_repository.dart';
import '../tools/logger.dart';
import 'workspace.dart';

/// 解析出的一块文件写入意图。
class FileEdit {
  final String path;
  final String content;
  const FileEdit(this.path, this.content);

  Map<String, dynamic> toJson() =>
      <String, dynamic>{'path': path, 'bytes': content.length};
}

class CodeTool {
  final Workspace workspace;
  final Logger logger;

  CodeTool({required this.workspace, required this.logger});

  /// 从模型原始输出解析文件编辑块。
  List<FileEdit> parseEdits(String raw) {
    final List<FileEdit> edits = <FileEdit>[];

    // 格式一：<<<FILE: path （可选 >>>） ... END_FILE>>>，逐行扫描更稳健。
    final List<String> lines = raw.split(RegExp(r'\r?\n'));
    final RegExp begin = RegExp(r'^\s*<<<FILE:\s*(.+?)\s*>>>\s*$');
    final RegExp beginNoArrow = RegExp(r'^\s*<<<FILE:\s*(.+?)\s*$');
    String? currentPath;
    final StringBuffer buf = StringBuffer();
    for (final String line in lines) {
      if (currentPath == null) {
        RegExpMatch? m = begin.firstMatch(line);
        m ??= beginNoArrow.firstMatch(line);
        if (m != null) {
          currentPath = m.group(1)!.trim();
          buf.clear();
        }
      } else {
        if (line.trim() == 'END_FILE>>>') {
          edits.add(FileEdit(currentPath, buf.toString()));
          currentPath = null;
          buf.clear();
        } else {
          if (buf.isNotEmpty) buf.writeln();
          buf.write(line);
        }
      }
    }
    if (edits.isNotEmpty) return edits;

    // 格式二：```path\ncontent\n```
    final RegExp fence = RegExp(
      r'```\s*([A-Za-z0-9_./\-]+\.[A-Za-z0-9]+)\s*\r?\n([\s\S]*?)```',
      multiLine: true,
    );
    for (final RegExpMatch m in fence.allMatches(raw)) {
      final String path = m.group(1)!.trim();
      final String content = m.group(2) ?? '';
      edits.add(FileEdit(path, content));
    }
    return edits;
  }

  /// 执行模型输出：解析并写入工作区。返回结构化结果（含 diff）。
  Future<Map<String, dynamic>> apply(
    String rawOutput, {
    String? targetPath,
    String reason = 'ai-edit',
  }) async {
    List<FileEdit> edits = parseEdits(rawOutput);
    if (edits.isEmpty && targetPath != null && targetPath.isNotEmpty) {
      // 无显式文件块：清理可能的首尾 ``` 包裹后整段写入。
      String content = rawOutput.trim();
      if (content.startsWith('```')) {
        content = content.replaceFirst(RegExp(r'^```[^\r\n]*\r?\n'), '');
        content = content.replaceFirst(RegExp(r'\r?\n?```$'), '');
      }
      edits = <FileEdit>[FileEdit(targetPath, content)];
    }
    if (edits.isEmpty) {
      return <String, dynamic>{
        'applied': 0,
        'message': '模型输出中未找到可写入的文件块',
        'raw_preview': rawOutput.length > 200
            ? '${rawOutput.substring(0, 200)}…'
            : rawOutput,
      };
    }

    final List<Map<String, dynamic>> results = <Map<String, dynamic>>[];
    for (final FileEdit e in edits) {
      try {
        final Map<String, dynamic> r = await workspace.writeFile(
          e.path,
          e.content,
          reason: reason,
          // AI 编辑在任务授权范围内，修改前已自动快照，可撤销/回退，故放行覆盖。
          confirmed: true,
        );
        results.add(<String, dynamic>{
          'path': e.path,
          'ok': true,
          'diff': r['diff'],
        });
      } on FileAccessException catch (err) {
        results.add(<String, dynamic>{
          'path': e.path,
          'ok': false,
          'error': err.message,
        });
      }
    }
    final int applied = results.where((Map<String, dynamic> r) => r['ok'] as bool).length;
    logger.info('code_tool', 'applied $applied/${edits.length} edits');
    return <String, dynamic>{
      'applied': applied,
      'total': edits.length,
      'edits': results,
    };
  }

  /// 生成给模型的系统提示，引导其输出可解析的文件块。
  String systemPrompt({String? targetPath}) {
    final String target = targetPath == null
        ? ''
        : '\n本次任务的默认目标文件是 $targetPath。';
    return '你是一名代码编写 Agent。只输出要写入的文件内容，使用如下格式：\n'
        '<<<FILE: 路径/文件名.扩展名\n'
        '完整文件内容\n'
        'END_FILE>>>\n'
        '可以输出多个文件块。不要输出解释性文字。$target';
  }

  /// 把解析结果编码为给消息总线/日志的紧凑 JSON。
  String toWire(List<FileEdit> edits) => jsonEncode(
      edits.map((FileEdit e) => e.toJson()).toList(growable: false));
}
