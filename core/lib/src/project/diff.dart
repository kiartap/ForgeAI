/// 差异计算与版本备份。
/// AI 修改文件前生成备份/版本记录，支持查看差异、撤销、回退和历史版本。

import 'dart:convert';
import 'dart:io';

import '../tools/logger.dart';
import 'file_repository.dart';

/// 行级 LCS 差异（足够用于展示修改前后对比）。
class DiffLine {
  final String type; // ' ' context | '+' added | '-' removed
  final String text;
  const DiffLine(this.type, this.text);

  @override
  String toString() => '$type $text';
}

class DiffEngine {
  /// 返回逐行差异。使用 LCS 动态规划。
  List<DiffLine> diff(String before, String after) {
    final List<String> a = before.split('\n');
    final List<String> b = after.split('\n');
    final int n = a.length;
    final int m = b.length;
    final List<List<int>> dp = List<List<int>>.generate(
        n + 1, (_) => List<int>.filled(m + 1, 0));
    for (int i = n - 1; i >= 0; i--) {
      for (int j = m - 1; j >= 0; j--) {
        dp[i][j] = a[i] == b[j]
            ? dp[i + 1][j + 1] + 1
            : (dp[i + 1][j] > dp[i][j + 1]
                ? dp[i + 1][j]
                : dp[i][j + 1]);
      }
    }
    final List<DiffLine> out = <DiffLine>[];
    int i = 0;
    int j = 0;
    while (i < n && j < m) {
      if (a[i] == b[j]) {
        out.add(DiffLine(' ', a[i]));
        i++;
        j++;
      } else if (dp[i + 1][j] >= dp[i][j + 1]) {
        out.add(DiffLine('-', a[i]));
        i++;
      } else {
        out.add(DiffLine('+', b[j]));
        j++;
      }
    }
    while (i < n) {
      out.add(DiffLine('-', a[i]));
      i++;
    }
    while (j < m) {
      out.add(DiffLine('+', b[j]));
      j++;
    }
    return out;
  }

  String renderText(List<DiffLine> lines) =>
      lines.map((DiffLine l) => l.toString()).join('\n');
}

/// 版本记录：保存每次修改前的完整内容。
class FileVersion {
  final String path;
  final String content;
  final DateTime at;
  final String reason;

  FileVersion(this.path, this.content, this.at, this.reason);

  Map<String, dynamic> toJson() => <String, dynamic>{
        'path': path,
        'content': content,
        'at': at.toIso8601String(),
        'reason': reason,
      };

  factory FileVersion.fromJson(Map<String, dynamic> j) => FileVersion(
        j['path'] as String? ?? '',
        j['content'] as String? ?? '',
        DateTime.tryParse(j['at'] as String? ?? '') ?? DateTime.now(),
        j['reason'] as String? ?? '',
      );
}

/// 版本仓库：每文件保留历史，支持撤销（回到上一版）与回退（指定版本）。
class VersionStore {
  final FileRepository repo;
  final Logger logger;
  final Map<String, List<FileVersion>> _versions = <String, List<FileVersion>>{};

  VersionStore({required this.repo, required this.logger});

  /// 修改前调用：记录当前内容为一个版本。
  void snapshot(String path, {String reason = 'before-ai-edit'}) {
    final String abs = repo.resolve(path);
    if (!File(abs).existsSync()) return;
    final String content = File(abs).readAsStringSync();
    _versions.putIfAbsent(abs, () => <FileVersion>[]).add(
          FileVersion(abs, content, DateTime.now(), reason),
        );
    logger.info('version', 'snapshot ${path} ($reason)');
  }

  List<FileVersion> history(String path) =>
      List<FileVersion>.unmodifiable(_versions[repo.resolve(path)] ?? <FileVersion>[]);

  /// 撤销：恢复到最近一个版本，并移除该版本记录。
  String? undo(String path) {
    final String abs = repo.resolve(path);
    final List<FileVersion>? list = _versions[abs];
    if (list == null || list.isEmpty) return null;
    final FileVersion v = list.removeLast();
    File(abs).writeAsStringSync(v.content);
    logger.info('version', 'undo ${path}');
    return v.content;
  }

  /// 回退到第 index 个版本（0 最早）。
  String? rollback(String path, int index) {
    final String abs = repo.resolve(path);
    final List<FileVersion>? list = _versions[abs];
    if (list == null || index < 0 || index >= list.length) return null;
    final FileVersion v = list[index];
    File(abs).writeAsStringSync(v.content);
    logger.info('version', 'rollback ${path} to version $index');
    return v.content;
  }

  /// 持久化版本库到 JSON（仅存于本地项目元数据，不含任何密钥）。
  String serialize() {
    final Map<String, dynamic> out = <String, dynamic>{};
    _versions.forEach((String k, List<FileVersion> v) {
      out[k] = v.map((FileVersion f) => f.toJson()).toList();
    });
    return jsonEncode(out);
  }

  void load(String jsonText) {
    final Map<String, dynamic> obj = jsonDecode(jsonText) as Map<String, dynamic>;
    obj.forEach((String k, dynamic v) {
      _versions[k] = (v as List<dynamic>)
          .map((dynamic e) => FileVersion.fromJson(e as Map<String, dynamic>))
          .toList();
    });
  }
}
