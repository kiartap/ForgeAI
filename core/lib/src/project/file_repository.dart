/// 文件仓储：浏览/新建/重命名/删除/搜索/替换，路径沙箱限制在项目与授权目录内。
/// 高风险操作（覆盖、批量修改、删除）需二次确认。
///
/// 沙箱同时校验：
///  1. 词法归一化后的路径必须位于项目根目录或显式授权目录内（阻止 `../` 逃逸）；
///  2. 逐段解析符号链接后的真实路径也必须位于真实根目录内（阻止项目内
///     symlink 指向外部目录的逃逸）。

import 'dart:io';

import '../security/permission_policy.dart';
import '../tools/logger.dart';
import 'project.dart';

class FileAccessException implements Exception {
  final String message;
  FileAccessException(this.message);
  @override
  String toString() => 'FileAccessException: $message';
}

class FileRepository {
  final Project project;
  final PermissionPolicy policy;
  final Logger logger;

  /// 用户额外授权的目录（绝对路径）。
  final List<String> extraAllowedRoots;

  FileRepository({
    required this.project,
    required this.policy,
    required this.logger,
    this.extraAllowedRoots = const <String>[],
  });

  bool get _caseInsensitive => Platform.isWindows;

  /// 把相对路径拼到项目根目录下，并做词法归一化。
  String _candidateAbs(String relOrAbs) {
    final String candidate =
        _isAbsolute(relOrAbs) || relOrAbs == '~' || relOrAbs.startsWith('~/')
            ? relOrAbs
            : '${project.rootPath}/$relOrAbs';
    return _normalize(candidate);
  }

  /// 校验路径是否在允许范围（项目根目录 + 显式授权目录），防止 ../ 与符号链接逃逸。
  bool isAllowed(String path) {
    try {
      final String abs = _candidateAbs(path);
      if (!_lexicallyAllowed(abs)) return false;
      final String real = _resolveReal(abs);
      return _lexicallyAllowed(real, resolveRoots: true);
    } catch (_) {
      return false;
    }
  }

  bool _lexicallyAllowed(String abs, {bool resolveRoots = false}) {
    final List<String> roots = <String>[
      _normalize(project.rootPath),
      ...extraAllowedRoots.map(_normalize),
    ];
    for (String root in roots) {
      if (resolveRoots) root = _resolveReal(root);
      final String a = _eq(abs);
      final String r = _eq(root);
      if (a == r || a.startsWith('$r/')) return true;
    }
    return false;
  }

  String _eq(String p) => _caseInsensitive ? p.toLowerCase() : p;

  String _normalize(String path) {
    // 展开 ~ 与相对路径，统一分隔符，解析 . 与 .. 段。
    // 不使用 Uri.file：它在 Windows 下对盘符/短名路径会抛
    // "Illegal character in path"，导致跨平台行为不一致。
    String p = path;
    if (p == '~' || p.startsWith('~/')) {
      final String home = Platform.environment['HOME'] ??
          Platform.environment['USERPROFILE'] ??
          '';
      p = p == '~' ? home : '$home${p.substring(1)}';
    }
    p = p.replaceAll('\\', '/');

    // 单独保留 Windows 盘符前缀（如 "C:"），使其不参与段解析。
    String prefix = '';
    if (p.length >= 2 && p.codeUnitAt(1) == 58 /* ':' */) {
      prefix = p.substring(0, 2);
      p = p.substring(2);
    }

    final bool absolute = p.startsWith('/');
    final List<String> segments = <String>[];
    for (final String seg in p.split('/')) {
      if (seg.isEmpty || seg == '.') continue;
      if (seg == '..') {
        if (segments.isNotEmpty) segments.removeLast();
        continue;
      }
      segments.add(seg);
    }
    final String body = segments.join('/');
    if (absolute) return '$prefix/$body';
    return '$prefix$body';
  }

  /// 逐段解析符号链接，得到真实绝对路径。
  /// 若某一级是悬空/无法解析的符号链接，抛出 [FileAccessException]（安全拒绝）。
  String _resolveReal(String abs) {
    final String normalized = _normalize(abs);
    String prefix = '';
    String rest = normalized;
    if (normalized.length >= 2 && normalized.codeUnitAt(1) == 58) {
      prefix = normalized.substring(0, 2); // e.g. C:
      rest = normalized.substring(2);
    }
    final bool absolute = rest.startsWith('/');
    if (!absolute) return normalized;

    String cur = prefix.isEmpty ? '/' : '$prefix/';
    for (final String seg in rest.split('/')) {
      if (seg.isEmpty) continue;
      final String next =
          cur == '/' ? '/$seg' : (cur.endsWith('/') ? '$cur$seg' : '$cur/$seg');
      final Link link = Link(next);
      bool isLink = false;
      try {
        isLink = FileSystemEntity.isLinkSync(next);
      } catch (_) {
        isLink = false;
      }
      if (isLink) {
        try {
          final String target = link.resolveSymbolicLinksSync();
          cur = target.replaceAll('\\', '/');
        } catch (_) {
          throw FileAccessException('符号链接无法解析: $next');
        }
      } else {
        cur = next;
      }
    }
    return cur;
  }

  bool _isAbsolute(String p) {
    if (p.startsWith('/') || p.startsWith('\\')) return true;
    // Windows 盘符：C:\... 或 C:/...
    if (p.length >= 3 &&
        p.codeUnitAt(1) == 58 &&
        (p.codeUnitAt(2) == 47 || p.codeUnitAt(2) == 92)) {
      return true;
    }
    return false;
  }

  String resolve(String relOrAbs) {
    // 相对路径统一拼到项目根目录下。
    final String abs = _candidateAbs(relOrAbs);
    if (!_lexicallyAllowed(abs)) {
      throw FileAccessException('路径超出项目/授权范围: $relOrAbs');
    }
    final String real = _resolveReal(abs);
    if (!_lexicallyAllowed(real, resolveRoots: true)) {
      throw FileAccessException('路径（经符号链接）超出项目/授权范围: $relOrAbs');
    }
    return real;
  }

  List<FileSystemEntity> list([String rel = '']) {
    final Directory dir =
        Directory(resolve(rel.isEmpty ? project.rootPath : rel));
    if (!dir.existsSync()) return <FileSystemEntity>[];
    return dir.listSync(followLinks: false);
  }

  String read(String path) => File(resolve(path)).readAsStringSync();

  /// 写入文件。risky 场景（已存在文件被覆盖）需二次确认。
  void write(String path, String content, {bool confirmed = false}) {
    final String abs = resolve(path);
    final File f = File(abs);
    final bool risky = f.existsSync();
    if (risky && !confirmed) {
      final bool ok = policy.confirm?.call(abs, 'overwrite') ?? false;
      if (!ok) throw FileAccessException('覆盖文件未获确认: $path');
    }
    f.parent.createSync(recursive: true);
    f.writeAsStringSync(content);
    logger.info('files', 'write ${_safe(abs)}');
  }

  void create(String path, {String content = ''}) {
    final String abs = resolve(path);
    final File f = File(abs);
    if (f.existsSync()) throw FileAccessException('文件已存在: $path');
    f.parent.createSync(recursive: true);
    f.writeAsStringSync(content);
  }

  void rename(String from, String to) {
    final String a = resolve(from);
    final String b = resolve(to);
    if (!File(a).existsSync() && !Directory(a).existsSync()) {
      throw FileAccessException('源不存在: $from');
    }
    File(a).renameSync(b);
  }

  /// 删除文件需二次确认。
  void delete(String path, {bool confirmed = false}) {
    final String abs = resolve(path);
    final bool ok = confirmed || (policy.confirm?.call(abs, 'delete') ?? false);
    if (!ok) throw FileAccessException('删除未获确认: $path');
    final File f = File(abs);
    final Directory d = Directory(abs);
    if (f.existsSync()) f.deleteSync();
    if (d.existsSync()) d.deleteSync(recursive: true);
    logger.warn('files', 'delete ${_safe(abs)}');
  }

  /// 在项目内搜索文本，返回 path:line。
  List<String> search(String needle, {int maxResults = 200}) {
    final List<String> hits = <String>[];
    final Directory root = Directory(resolve(project.rootPath));
    if (!root.existsSync()) return hits;
    for (final FileSystemEntity e
        in root.listSync(recursive: true, followLinks: false)) {
      if (e is! File) continue;
      final String path = e.path.replaceAll('\\', '/');
      if (path.contains('/.git/')) continue;
      String content;
      try {
        content = e.readAsStringSync();
      } catch (_) {
        continue; // 二进制或不可读文件跳过
      }
      final List<String> lines = content.split('\n');
      for (int i = 0; i < lines.length && hits.length < maxResults; i++) {
        if (lines[i].contains(needle))
          hits.add('$path:${i + 1}: ${lines[i].trim()}');
      }
      if (hits.length >= maxResults) break;
    }
    return hits;
  }

  /// 批量替换。需二次确认。
  int replace(String needle, String replacement, {bool confirmed = false}) {
    final bool ok = confirmed ||
        (policy.confirm?.call(project.rootPath, 'bulk_replace') ?? false);
    if (!ok) throw FileAccessException('批量替换未获确认');
    int count = 0;
    final Directory root = Directory(resolve(project.rootPath));
    for (final FileSystemEntity e
        in root.listSync(recursive: true, followLinks: false)) {
      if (e is! File) continue;
      final String path = e.path.replaceAll('\\', '/');
      if (path.contains('/.git/')) continue;
      String content;
      try {
        content = e.readAsStringSync();
      } catch (_) {
        continue;
      }
      if (!content.contains(needle)) continue;
      e.writeAsStringSync(content.replaceAll(needle, replacement));
      count += 1;
    }
    logger.warn('files', 'bulk replace $needle -> ... in $count files');
    return count;
  }

  String _safe(String path) =>
      path.length > 80 ? '${path.substring(0, 80)}…' : path;
}
