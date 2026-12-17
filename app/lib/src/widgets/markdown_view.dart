import 'dart:io';

import 'package:material_ui/material_ui.dart';
import '../theme.dart';

/// 轻量 Markdown 渲染：标题、列表、加粗、行内代码、围栏代码块。
/// 不引入第三方依赖，输入经过纯文本 TextSpan 构造，安全无注入。
class MarkdownView extends StatelessWidget {
  final String text;
  final Color color;
  final double fontSize;

  /// 项目根：回复里的 `![x](相对路径)` 按它解析成本地图片。
  final String? rootPath;
  const MarkdownView({
    super.key,
    required this.text,
    this.color = AppColors.ink,
    this.fontSize = 13.5,
    this.rootPath,
  });

  @override
  Widget build(BuildContext context) {
    final List<_Block> blocks = _parse(text);
    if (blocks.isEmpty) {
      return SelectableText('…',
          style: TextStyle(fontSize: fontSize, color: color));
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children:
          blocks.map((_Block b) => _buildBlock(b)).toList(growable: false),
    );
  }

  Widget _buildBlock(_Block b) {
    if (b.image != null) return _buildImage(b);
    if (b.code != null) {
      return Container(
        width: double.infinity,
        margin: const EdgeInsets.symmetric(vertical: 5),
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: const Color(0xFFF6F8FA),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: AppColors.line),
        ),
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: SelectableText(
            b.code!,
            style: const TextStyle(
              fontFamily: 'monospace',
              fontSize: 11.8,
              height: 1.55,
              color: AppColors.mono,
            ),
          ),
        ),
      );
    }
    if (b.blank) return const SizedBox(height: 6);
    final List<InlineSpan> spans = _inline(b.text,
        baseSize: b.heading
            ? fontSize +
                (b.level == 1
                    ? 3
                    : b.level == 2
                        ? 1.5
                        : 0.5)
            : fontSize,
        baseColor: color,
        bold: b.heading || b.numbered == null && b.bullet ? false : b.heading);
    Widget line = SelectableText.rich(TextSpan(
      style: TextStyle(
        fontSize: b.heading
            ? fontSize +
                (b.level == 1
                    ? 3
                    : b.level == 2
                        ? 1.5
                        : 0.5)
            : fontSize,
        height: 1.62,
        color: color,
        fontWeight: b.heading ? FontWeight.w700 : FontWeight.w400,
      ),
      children: spans,
    ));
    if (b.bullet || b.numbered != null) {
      line = Padding(
        padding: const EdgeInsets.only(left: 4, top: 1.5, bottom: 1.5),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            SizedBox(
              width: 18,
              child: Text(
                b.numbered != null ? '${b.numbered}.' : '•',
                style: TextStyle(
                  fontSize: fontSize,
                  height: 1.62,
                  color: AppColors.ink3,
                  fontWeight:
                      b.numbered != null ? FontWeight.w600 : FontWeight.w700,
                ),
              ),
            ),
            Expanded(child: line),
          ],
        ),
      );
    }
    return line;
  }

  /// 图片块：项目内相对路径直接读本地文件，加载失败给出可读提示。
  Widget _buildImage(_Block b) {
    final String raw = b.image!.trim();
    final String rel = raw.replaceFirst(RegExp(r'^\./'), '');
    final String? root = rootPath;
    if (RegExp(r'^https?:', caseSensitive: false).hasMatch(rel) || root == null) {
      return _imagePlaceholder('图片：$rel');
    }
    final File file = File('$root/$rel');
    return Container(
      margin: const EdgeInsets.symmetric(vertical: 8),
      constraints: const BoxConstraints(maxHeight: 380),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: AppColors.line),
        color: AppColors.bgMuted,
      ),
      clipBehavior: Clip.antiAlias,
      child: Image.file(
        file,
        fit: BoxFit.contain,
        errorBuilder: (BuildContext c, Object e, StackTrace? st) =>
            _imagePlaceholder('图片没找到：$rel'),
      ),
    );
  }

  Widget _imagePlaceholder(String text) => Container(
        margin: const EdgeInsets.symmetric(vertical: 8),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: AppColors.line),
          color: AppColors.bgMuted,
        ),
        child: Text(text,
            style: const TextStyle(
                fontSize: 12, color: AppColors.ink3, fontFamily: 'monospace')),
      );

  static List<_Block> _parse(String src) {
    final List<String> lines = src.replaceAll('\r\n', '\n').split('\n');
    final List<_Block> out = <_Block>[];
    final StringBuffer para = StringBuffer();
    void flushPara() {
      if (para.isNotEmpty) {
        out.add(_Block(text: para.toString().trim()));
        para.clear();
      }
    }

    bool inCode = false;
    final StringBuffer code = StringBuffer();
    bool firstCodeLine = true;
    for (final String raw in lines) {
      final String t = raw.trimRight();
      if (t.trimLeft().startsWith('```')) {
        if (inCode) {
          out.add(
              _Block(code: code.toString().replaceFirst(RegExp(r'\n$'), '')));
          code.clear();
          inCode = false;
          firstCodeLine = true;
        } else {
          flushPara();
          inCode = true;
        }
        continue;
      }
      if (inCode) {
        if (!firstCodeLine) code.write('\n');
        code.write(raw);
        firstCodeLine = false;
        continue;
      }
      final String trim = t.trim();
      if (trim.isEmpty) {
        flushPara();
        if (out.isNotEmpty && !out.last.blank && out.last.code == null) {
          out.add(_Block(blank: true));
        }
        continue;
      }
      final RegExpMatch? img =
          RegExp(r'^!\[([^\]]*)\]\(([^)\s]+)\)$').firstMatch(trim);
      if (img != null) {
        flushPara();
        out.add(_Block(image: img.group(2), text: img.group(1) ?? ''));
        continue;
      }
      final RegExpMatch? h = RegExp(r'^(#{1,4})\s+(.*)$').firstMatch(trim);
      if (h != null) {
        flushPara();
        out.add(_Block(
            text: h.group(2)!, heading: true, level: h.group(1)!.length));
        continue;
      }
      final RegExpMatch? bullet = RegExp(r'^[-*•]\s+(.*)$').firstMatch(trim);
      if (bullet != null) {
        flushPara();
        out.add(_Block(text: bullet.group(1)!, bullet: true));
        continue;
      }
      final RegExpMatch? num =
          RegExp(r'^(\d{1,3})[.、)]\s+(.*)$').firstMatch(trim);
      if (num != null) {
        flushPara();
        out.add(
            _Block(text: num.group(2)!, numbered: int.parse(num.group(1)!)));
        continue;
      }
      if (para.isNotEmpty) para.write('\n');
      para.write(trim);
    }
    if (inCode && code.isNotEmpty) {
      out.add(_Block(code: code.toString().replaceFirst(RegExp(r'\n$'), '')));
    }
    flushPara();
    return out;
  }

  /// 行内格式：`code`、**bold**、*italic*（仅粗体与代码）。
  static List<InlineSpan> _inline(
    String s, {
    required double baseSize,
    required Color baseColor,
    required bool bold,
  }) {
    final List<InlineSpan> spans = <InlineSpan>[];
    final RegExp re = RegExp(r'`([^`\n]+)`|\*\*([^*\n]+)\*\*');
    int last = 0;
    for (final RegExpMatch m in re.allMatches(s)) {
      if (m.start > last) {
        spans.add(TextSpan(text: s.substring(last, m.start)));
      }
      if (m.group(1) != null) {
        spans.add(TextSpan(
          text: ' ${m.group(1)} ',
          style: TextStyle(
            fontFamily: 'monospace',
            fontSize: baseSize - 1.2,
            color: AppColors.mono,
            backgroundColor: AppColors.bgMuted,
          ),
        ));
      } else {
        spans.add(TextSpan(
          text: m.group(2),
          style: const TextStyle(fontWeight: FontWeight.w700),
        ));
      }
      last = m.end;
    }
    if (last < s.length) spans.add(TextSpan(text: s.substring(last)));
    return spans;
  }
}

class _Block {
  final String text;
  final String? code;
  final String? image;
  final bool heading;
  final int level;
  final bool bullet;
  final int? numbered;
  final bool blank;
  _Block({
    this.text = '',
    this.code,
    this.image,
    this.heading = false,
    this.level = 0,
    this.bullet = false,
    this.numbered,
    this.blank = false,
  });
}
