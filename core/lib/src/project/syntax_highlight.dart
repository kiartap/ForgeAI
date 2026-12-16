/// 基础语法高亮：把源码切分为带类别的 token，供桌面 RichText 与网页 HTML 复用。
/// 首版仅做词法级高亮（关键字/字符串/注释/数字/普通），不做完整语法分析。

import 'dart:convert';

/// token 类别。
enum TokenKind { plain, keyword, string, comment, number, annotation }

class CodeToken {
  final String text;
  final TokenKind kind;
  const CodeToken(this.text, this.kind);

  Map<String, dynamic> toJson() =>
      <String, dynamic>{'text': text, 'kind': kind.name};
}

class DartHighlighter {
  static const Set<String> _keywords = <String>{
    'abstract',
    'as',
    'assert',
    'async',
    'await',
    'base',
    'break',
    'case',
    'catch',
    'class',
    'const',
    'continue',
    'default',
    'deferred',
    'do',
    'dynamic',
    'else',
    'enum',
    'export',
    'extends',
    'extension',
    'external',
    'factory',
    'false',
    'final',
    'finally',
    'for',
    'get',
    'hide',
    'if',
    'implements',
    'import',
    'in',
    'interface',
    'is',
    'late',
    'library',
    'mixin',
    'new',
    'null',
    'on',
    'operator',
    'part',
    'required',
    'rethrow',
    'return',
    'sealed',
    'set',
    'show',
    'static',
    'super',
    'switch',
    'sync',
    'this',
    'throw',
    'true',
    'try',
    'typedef',
    'var',
    'void',
    'when',
    'while',
    'with',
    'yield',
  };

  /// 将源码切成带类别的 token（保留空白与换行原文）。
  static List<CodeToken> tokenize(String source) {
    final List<CodeToken> out = <CodeToken>[];
    final RegExp pattern = RegExp(
      r"//[^\n]*|/\*[\s\S]*?\*/|'(?:\\.|[^'\\])*'|" // 注释与单引号字符串
      r'"(?:\\.|[^"\\])*"|' // 双引号字符串（单引号 raw 避免转义歧义）
      r"@[A-Za-z_]\w*|\b\d+(?:\.\d+)?\b|\b[A-Za-z_]\w*\b",
    );
    int cursor = 0;
    for (final RegExpMatch m in pattern.allMatches(source)) {
      if (m.start > cursor) {
        out.add(CodeToken(source.substring(cursor, m.start), TokenKind.plain));
      }
      final String s = m.group(0)!;
      TokenKind kind;
      if (s.startsWith('//') || s.startsWith('/*')) {
        kind = TokenKind.comment;
      } else if (s.startsWith("'") || s.startsWith('"')) {
        kind = TokenKind.string;
      } else if (s.startsWith('@')) {
        kind = TokenKind.annotation;
      } else if (RegExp(r'^\d').hasMatch(s)) {
        kind = TokenKind.number;
      } else if (_keywords.contains(s)) {
        kind = TokenKind.keyword;
      } else {
        kind = TokenKind.plain;
      }
      out.add(CodeToken(s, kind));
      cursor = m.end;
    }
    if (cursor < source.length) {
      out.add(CodeToken(source.substring(cursor), TokenKind.plain));
    }
    return out;
  }

  /// 生成带 class 的 HTML（class 名供 CSS 着色）。做 HTML 转义防注入。
  static String toHtml(String source) {
    final StringBuffer sb = StringBuffer();
    for (final CodeToken t in tokenize(source)) {
      final String escaped = const HtmlEscape().convert(t.text);
      if (t.kind == TokenKind.plain) {
        sb.write(escaped);
      } else {
        sb.write('<span class="tok-${t.kind.name}">$escaped</span>');
      }
    }
    return sb.toString();
  }
}
