import 'dart:convert';
import 'dart:io';

/// 仓库地图（repo map）：把项目里的文件与关键符号压成一小段结构总览，
/// 注入主控 / 子 Agent 的系统提示词。
///
/// 目的：模型不必盲猜路径、盲翻文件——它先看到"有哪些文件、每个文件里
/// 有哪些类与函数"，再决定读哪个文件。这是 Aider 一类工具在真实仓库里
/// 明显更"聪明"的主要原因，也让子 Agent 写文件时更容易给出正确 path。
///
/// 纯 Dart 实现（不引第三方依赖）：按语言用轻量正则抽取顶层符号，
/// 不追求 100% 精确，只要"够模型定位"。
class RepoMapBuilder {
  RepoMapBuilder({
    required String root,
    this.maxFiles = 800,
    this.maxBytesPerFile = 200 * 1024,
  }) : root = normalizeRoot(root);

  /// 项目根目录（绝对路径，正斜杠形式）。
  final String root;

  /// 最多扫描的文件数，防止超大仓库拖慢首轮。
  final int maxFiles;

  /// 单文件读取上限，超过只抽文件名不抽符号。
  final int maxBytesPerFile;

  /// 不进入的目录。
  static const Set<String> skipDirs = <String>{
    '.git',
    '.hg',
    '.svn',
    '.dart_tool',
    '.idea',
    '.vscode',
    '.gradle',
    '.venv',
    'venv',
    'node_modules',
    'build',
    'dist',
    'out',
    'target',
    'coverage',
    '.next',
    '.nuxt',
    '.svelte-kit',
    'Pods',
    '.pub-cache',
    'generated',
  };

  static const Set<String> codeExtensions = <String>{
    '.dart',
    '.ts',
    '.tsx',
    '.js',
    '.jsx',
    '.mjs',
    '.cjs',
    '.vue',
    '.svelte',
    '.py',
    '.go',
    '.rs',
    '.java',
    '.kt',
    '.kts',
    '.swift',
    '.m',
    '.mm',
    '.cs',
    '.c',
    '.h',
    '.cc',
    '.cpp',
    '.hpp',
    '.rb',
    '.php',
    '.lua',
    '.sh',
  };

  static final Map<String, List<RegExp>> _patterns = <String, List<RegExp>>{
    '.dart': <RegExp>[
      RegExp(
          r'^\s*(?:abstract\s+|base\s+|final\s+|sealed\s+|interface\s+)?class\s+([A-Za-z_]\w*)'),
      RegExp(r'^\s*(?:mixin|enum|extension|typedef)\s+([A-Za-z_]\w*)'),
      RegExp(
          r'^\s{0,4}(?:static\s+)?(?:Future(?:<[^>()]*>)?|Stream(?:<[^>()]*>)?|void|String|int|double|bool|num|dynamic|[A-Z][\w<>,\s\?]*)\??\s+([a-z_]\w*)\s*\('),
    ],
    '.ts': _jsLike,
    '.tsx': _jsLike,
    '.js': _jsLike,
    '.jsx': _jsLike,
    '.mjs': _jsLike,
    '.cjs': _jsLike,
    '.vue': _jsLike,
    '.svelte': _jsLike,
    '.py': <RegExp>[
      RegExp(r'^\s*(?:async\s+)?def\s+(\w+)'),
      RegExp(r'^\s*class\s+(\w+)'),
    ],
    '.go': <RegExp>[
      RegExp(r'^func\s+(?:\([^)]*\)\s*)?(\w+)'),
      RegExp(r'^type\s+(\w+)'),
    ],
    '.rs': <RegExp>[
      RegExp(
          r'^\s*(?:pub(?:\([^)]*\))?\s+)?(?:async\s+)?(?:fn|struct|enum|trait)\s+(\w+)'),
    ],
    '.swift': _cLike,
    '.kt': _cLike,
    '.kts': _cLike,
    '.java': _cLike,
    '.cs': _cLike,
    '.m': _cLike,
    '.mm': _cLike,
    '.c': _cLike,
    '.h': _cLike,
    '.cc': _cLike,
    '.cpp': _cLike,
    '.hpp': _cLike,
  };

  static final List<RegExp> _jsLike = <RegExp>[
    RegExp(
        r'^\s*(?:export\s+)?(?:default\s+)?(?:async\s+)?(?:abstract\s+)?(?:class|interface|enum|type|function|const|let)\s+([A-Za-z_$][\w$]*)'),
  ];

  static final List<RegExp> _cLike = <RegExp>[
    RegExp(
        r'^\s*(?:@\w+\s*)*(?:(?:public|private|protected|internal|open|final|abstract|static|data|sealed|partial|export)\s+)*(?:class|interface|enum|struct|fun|record|protocol)\s+([A-Za-z_]\w*)'),
    RegExp(
        r'^\s*(?:public|private|protected|internal|static|inline|constexpr)\s+[\w:<>\*&\s]+\s+([A-Za-z_]\w*)\s*\('),
  ];

  /// 入口文件，排序时给一点基础分。
  static const Set<String> entryNames = <String>{
    'main.dart',
    'app.dart',
    'index.ts',
    'index.js',
    'index.tsx',
    'main.py',
    'main.go',
    'main.rs',
    'lib.rs',
    'main.kt',
    'main.c',
    'main.cpp',
    'App.swift',
  };

  static final Map<String, _CachedScan> _cache = <String, _CachedScan>{};
  static const Duration cacheTtl = Duration(seconds: 8);

  static String normalizeRoot(String p) {
    String out = p.replaceAll(r'\', '/');
    while (out.length > 1 && out.endsWith('/')) {
      out = out.substring(0, out.length - 1);
    }
    return out;
  }

  /// 文件内容变化后清缓存（写/删/重命名时调用）。
  static void invalidate([String? root]) {
    if (root == null) {
      _cache.clear();
      return;
    }
    _cache.remove(normalizeRoot(root));
  }

  /// 扫描仓库（带短 TTL 缓存）。
  List<FileSymbols> scan({bool refresh = false}) {
    final _CachedScan? hit = _cache[root];
    if (!refresh && hit != null && hit.isFresh) return hit.files;
    final List<FileSymbols> files = <FileSymbols>[];
    final Directory dir = Directory(root);
    if (!dir.existsSync()) {
      _cache[root] = _CachedScan(files, DateTime.now());
      return files;
    }
    int count = 0;
    try {
      final List<FileSystemEntity> entries =
          dir.listSync(recursive: true, followLinks: false);
      entries.sort(
          (FileSystemEntity a, FileSystemEntity b) => a.path.compareTo(b.path));
      for (final FileSystemEntity e in entries) {
        if (count >= maxFiles) break;
        if (e is! File) continue;
        final String rel = _relative(e.path);
        if (rel.isEmpty) continue;
        if (_skipped(rel)) continue;
        final String ext = _ext(rel);
        if (!codeExtensions.contains(ext)) continue;
        count += 1;
        files.add(_parse(rel, e));
      }
    } catch (_) {
      // 权限或竞态失败：返回已收集到的部分。
    }
    _cache[root] = _CachedScan(files, DateTime.now());
    return files;
  }

  /// 生成注入提示词的仓库地图。
  ///
  /// [taskText] 为当前任务文本，用来给文件排序；[maxChars] 是硬预算，
  /// 超出后截断并提示模型用 fs.list / fs.search 继续定位。
  String build(String taskText,
      {int maxChars = 4200, int maxSymbolsPerFile = 8}) {
    final List<FileSymbols> files = scan();
    if (files.isEmpty) return '';
    final _Query query = _Query.from(taskText);
    final List<FileSymbols> ranked = List<FileSymbols>.of(files);
    final Map<String, double> scores = <String, double>{
      for (final FileSymbols f in files) f.path: _score(f, query),
    };
    ranked.sort((FileSymbols a, FileSymbols b) {
      final int byScore = (scores[b.path] ?? 0).compareTo(scores[a.path] ?? 0);
      if (byScore != 0) return byScore;
      return a.path.length.compareTo(b.path.length);
    });

    final StringBuffer sb = StringBuffer();
    sb.writeln('项目结构（当前仓库真实文件与关键符号，按与任务的相关度排序；'
        '写文件前必须先用 fs.list 确认目录存在，path 要与这里一致）：');
    int used = sb.length;
    int listed = 0;
    for (final FileSymbols f in ranked) {
      final String block = _render(f, maxSymbolsPerFile);
      if (used + block.length > maxChars) break;
      sb.write(block);
      used += block.length;
      listed += 1;
    }
    if (listed < ranked.length) {
      sb.writeln(
          '…（另有 ${ranked.length - listed} 个文件未列出，需要时用 fs.list / fs.search 定位）');
    }
    return sb.toString().trimRight();
  }

  /// 给"主控做计划"用的精简文件清单（只有路径，省 token）。
  String fileIndex({int maxChars = 1600}) {
    final List<FileSymbols> files = scan();
    if (files.isEmpty) return '';
    final StringBuffer sb = StringBuffer();
    sb.writeln('仓库文件（节选）：');
    int used = sb.length;
    for (final FileSymbols f in files) {
      final String line = '  ${f.path}\n';
      if (used + line.length > maxChars) break;
      sb.write(line);
      used += line.length;
    }
    return sb.toString().trimRight();
  }

  String _relative(String abs) {
    String p = abs.replaceAll(r'\', '/');
    if (p == root) return '';
    if (p.startsWith('$root/')) p = p.substring(root.length + 1);
    return p;
  }

  bool _skipped(String rel) {
    for (final String segment in rel.split('/')) {
      if (skipDirs.contains(segment)) return true;
      if (segment.startsWith('.') && segment != '.' && segment.length > 1) {
        return true;
      }
    }
    return false;
  }

  String _ext(String rel) {
    final int i = rel.lastIndexOf('.');
    if (i < 0) return '';
    return rel.substring(i).toLowerCase();
  }

  FileSymbols _parse(String rel, File file) {
    final List<RegExp>? patterns = _patterns[_ext(rel)];
    if (patterns == null) return FileSymbols(rel, const <String>[]);
    String text;
    try {
      final int size = file.lengthSync();
      if (size > maxBytesPerFile) return FileSymbols(rel, const <String>[]);
      text = utf8.decode(file.readAsBytesSync(), allowMalformed: true);
    } catch (_) {
      return FileSymbols(rel, const <String>[]);
    }
    final List<String> symbols = <String>[];
    final Set<String> seen = <String>{};
    int lines = 0;
    for (final String rawLine in const LineSplitter().convert(text)) {
      lines += 1;
      if (lines > 6000) break;
      if (rawLine.length > 300) continue;
      for (final RegExp re in patterns) {
        final RegExpMatch? m = re.firstMatch(rawLine);
        if (m == null) continue;
        final String name = m.group(1) ?? '';
        if (name.isEmpty) continue;
        if (seen.add(name)) symbols.add(name);
        break;
      }
      if (symbols.length >= 40) break;
    }
    return FileSymbols(rel, symbols);
  }

  String _render(FileSymbols f, int maxSymbols) {
    final StringBuffer sb = StringBuffer('${f.path}\n');
    if (f.symbols.isNotEmpty) {
      final List<String> shown =
          f.symbols.take(maxSymbols).toList(growable: false);
      final String more = f.symbols.length > shown.length
          ? ' …(+${f.symbols.length - shown.length})'
          : '';
      sb.writeln('  ${shown.join(', ')}$more');
    }
    return sb.toString();
  }

  double _score(FileSymbols f, _Query q) {
    double s = 0;
    final String path = f.path.toLowerCase();
    final String base = _basename(path);
    for (final String t in q.tokens) {
      if (t.length < 2) continue;
      if (base.contains(t)) {
        s += 4;
      } else if (path.contains(t)) {
        s += 2;
      }
      for (final String sym in f.symbols) {
        if (sym.toLowerCase().contains(t)) {
          s += 2;
          break;
        }
      }
    }
    for (final String p in q.paths) {
      final String lp = p.toLowerCase();
      if (path == lp || path.endsWith('/$lp') || path.startsWith(lp)) s += 6;
    }
    for (final String dir in q.dirHints) {
      if (path.startsWith('$dir/')) s += 3;
    }
    if (entryNames.contains(_basename(f.path))) s += 1.5;
    final bool isTest = f.path.contains('/test/') ||
        f.path.contains('/__tests__/') ||
        base.endsWith('_test.dart') ||
        base.startsWith('test_');
    if (isTest && !q.testFocused) s -= 2;
    if (isTest && q.testFocused) s += 2;
    s += f.symbols.length.clamp(0, 10) * 0.05;
    if (q.tokens.isEmpty && q.paths.isEmpty) {
      // 没有可匹配信息时，倾向"有结构、路径短"的核心文件。
      s += 3.0 / (1 + path.length);
    }
    return s;
  }

  String _basename(String path) {
    final int i = path.lastIndexOf('/');
    return i < 0 ? path : path.substring(i + 1);
  }
}

/// 单个文件的路径与顶层符号。
class FileSymbols {
  const FileSymbols(this.path, this.symbols);

  final String path;
  final List<String> symbols;
}

class _CachedScan {
  _CachedScan(this.files, this.at);

  final List<FileSymbols> files;
  final DateTime at;

  bool get isFresh => DateTime.now().difference(at) < RepoMapBuilder.cacheTtl;
}

/// 从任务文本里抽出的检索线索。
class _Query {
  _Query(this.tokens, this.paths, this.dirHints, this.testFocused);

  final Set<String> tokens;
  final List<String> paths;
  final Set<String> dirHints;
  final bool testFocused;

  static final RegExp _asciiWord = RegExp(r'[A-Za-z_][A-Za-z0-9_]{1,}');
  static final RegExp _pathLike =
      RegExp(r'[A-Za-z0-9_\-./]+\.[A-Za-z0-9]{1,8}');

  factory _Query.from(String text) {
    final Set<String> tokens = <String>{};
    final List<String> paths = <String>[];
    final Set<String> dirs = <String>{};
    for (final RegExpMatch m in _pathLike.allMatches(text)) {
      final String raw = m.group(0) ?? '';
      if (raw.contains('/') || raw.contains('.')) {
        final String p = raw.replaceAll(RegExp(r'^\./'), '');
        if (p.isNotEmpty && !paths.contains(p)) paths.add(p);
        final int slash = p.lastIndexOf('/');
        if (slash > 0) dirs.add(p.substring(0, slash));
      }
    }
    for (final RegExpMatch m in _asciiWord.allMatches(text)) {
      final String w = (m.group(0) ?? '').toLowerCase();
      if (w.length < 2) continue;
      if (const <String>{
        'the',
        'and',
        'for',
        'with',
        'that',
        'this',
        'you',
        'are',
        'does',
        'not',
        'use',
        'add',
        'fix',
        'make',
        'from',
        'into',
        'all',
        'any',
        'code',
        'file',
        'files',
        'need',
        'should',
        'must',
        'also',
        'when',
        'then',
        'will',
        'can',
        'has',
        'have',
        'but',
        'its',
        'out',
        'new',
        'one',
        'two',
        'more',
        'let',
        'get',
        'set',
        'run',
        'now',
        'via',
      }.contains(w)) {
        continue;
      }
      tokens.add(w);
    }
    final String lower = text.toLowerCase();
    final bool testFocused = lower.contains('测试') ||
        lower.contains('test') ||
        lower.contains('用例') ||
        lower.contains('spec');
    return _Query(tokens, paths, dirs, testFocused);
  }
}
