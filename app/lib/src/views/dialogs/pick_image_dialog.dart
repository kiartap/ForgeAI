import 'dart:io';

import 'package:material_ui/material_ui.dart';
import '../../theme.dart';

/// 选一张项目内的图片（网页端是粘贴/拖拽，桌面端用这个面板补齐同一件事）。
///
/// 只做一件事：列出项目里的 png/jpg/webp/gif，返回相对路径；不看二进制内容，
/// 真正的"看不看图"由模型拿路径调 img.view 决定。
Future<String?> pickProjectImage(
  BuildContext context, {
  required String rootPath,
}) {
  return showDialog<String>(
    context: context,
    builder: (_) => _PickImageDialog(rootPath: rootPath),
  );
}

const Set<String> _imageExts = <String>{'png', 'jpg', 'jpeg', 'webp', 'gif'};
const int _maxEntries = 400;

class _PickImageDialog extends StatefulWidget {
  final String rootPath;
  const _PickImageDialog({required this.rootPath});

  @override
  State<_PickImageDialog> createState() => _PickImageDialogState();
}

class _PickImageDialogState extends State<_PickImageDialog> {
  List<_ImgEntry> _items = const <_ImgEntry>[];
  bool _loading = true;
  String _query = '';

  @override
  void initState() {
    super.initState();
    _scan();
  }

  void _scan() {
    final List<_ImgEntry> found = <_ImgEntry>[];
    final Directory root = Directory(widget.rootPath);
    try {
      if (root.existsSync()) {
        for (final FileSystemEntity e
            in root.listSync(recursive: true, followLinks: false)) {
          if (found.length >= _maxEntries) break;
          final String path = e.path;
          if (path.contains('/.git/') || path.contains(r'\.git\')) continue;
          if (e is! File) continue;
          final String ext =
              path.split('.').last.toLowerCase().split(r'\').first;
          if (!_imageExts.contains(ext)) continue;
          found.add(_ImgEntry(
            path: path,
            rel: path
                .substring(widget.rootPath.length)
                .replaceFirst(RegExp(r'^[/\\]'), ''),
            modified: e.statSync().modified,
          ));
        }
      }
    } catch (_) {
      // 权限或消失的目录：有多少算多少。
    }
    found.sort((_ImgEntry a, _ImgEntry b) => b.modified.compareTo(a.modified));
    if (!mounted) return;
    setState(() {
      _items = found;
      _loading = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final List<_ImgEntry> shown = _query.isEmpty
        ? _items
        : _items
            .where((_ImgEntry e) =>
                e.rel.toLowerCase().contains(_query.toLowerCase()))
            .toList(growable: false);
    return Dialog(
      backgroundColor: AppColors.bg,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 760, maxHeight: 620),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 16, 18, 8),
              child: Row(
                children: <Widget>[
                  const Text('选择图片',
                      style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                          color: AppColors.ink)),
                  const SizedBox(width: 10),
                  Text('${_items.length} 张',
                      style: const TextStyle(
                          fontSize: 12, color: AppColors.ink4)),
                  const Spacer(),
                  IconButton(
                    icon: const Icon(Icons.close_rounded, size: 18),
                    color: AppColors.ink3,
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 18),
              child: TextField(
                onChanged: (String v) => setState(() => _query = v),
                style: const TextStyle(fontSize: 13, color: AppColors.ink),
                decoration: InputDecoration(
                  isDense: true,
                  hintText: '按路径筛选，如 uploads / screenshots',
                  hintStyle:
                      const TextStyle(fontSize: 13, color: AppColors.ink4),
                  filled: true,
                  fillColor: AppColors.bgSubtle,
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(10),
                    borderSide: BorderSide.none,
                  ),
                  contentPadding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                ),
              ),
            ),
            const SizedBox(height: 10),
            Flexible(
              child: _loading
                  ? const Padding(
                      padding: EdgeInsets.all(40),
                      child: Text('正在扫描项目…',
                          style: TextStyle(
                              fontSize: 13, color: AppColors.ink4)),
                    )
                  : shown.isEmpty
                      ? const Padding(
                          padding: EdgeInsets.all(40),
                          child: Text(
                            '项目里还没有图片。让 Agent 截一张（shot.page），\n或者把图片放进项目目录后再来选。',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                                fontSize: 13, height: 1.7, color: AppColors.ink4),
                          ),
                        )
                      : GridView.builder(
                          padding: const EdgeInsets.fromLTRB(18, 0, 18, 16),
                          gridDelegate:
                              const SliverGridDelegateWithMaxCrossAxisExtent(
                            maxCrossAxisExtent: 150,
                            mainAxisSpacing: 10,
                            crossAxisSpacing: 10,
                            childAspectRatio: 0.92,
                          ),
                          itemCount: shown.length,
                          itemBuilder: (BuildContext c, int i) {
                            final _ImgEntry e = shown[i];
                            return _Thumb(
                              entry: e,
                              onTap: () => Navigator.of(context).pop(e.rel),
                            );
                          },
                        ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ImgEntry {
  final String path;
  final String rel;
  final DateTime modified;
  _ImgEntry(
      {required this.path, required this.rel, required this.modified});
}

class _Thumb extends StatelessWidget {
  final _ImgEntry entry;
  final VoidCallback onTap;
  const _Thumb({required this.entry, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return Material(
      color: AppColors.bgSubtle,
      borderRadius: BorderRadius.circular(10),
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: onTap,
        child: Container(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: AppColors.line, width: 0.6),
          ),
          clipBehavior: Clip.antiAlias,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Expanded(
                child: Image.file(
                  File(entry.path),
                  fit: BoxFit.cover,
                  errorBuilder: (_, __, ___) => const Center(
                    child: Icon(Icons.broken_image_outlined,
                        size: 18, color: AppColors.ink4),
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(6, 4, 6, 5),
                child: Text(
                  entry.rel,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                      fontSize: 10.5,
                      fontFamily: 'monospace',
                      color: AppColors.ink3),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
