import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:forgeai_core/forgeai_core.dart' as core;
import '../../state/app_state.dart';
import '../../theme.dart';
import 'terminal_panel.dart';

/// 文件面板：文件树 + 语法高亮预览 + 编辑保存 + 差异/历史/撤销 + 日志。
class FilePanel extends StatefulWidget {
  final AppState state;
  final String? initialPath;
  final VoidCallback? onPathConsumed;

  const FilePanel({
    super.key,
    required this.state,
    this.initialPath,
    this.onPathConsumed,
  });

  @override
  State<FilePanel> createState() => _FilePanelState();
}

class _FilePanelState extends State<FilePanel> {
  final TextEditingController _editor = TextEditingController();
  String _cwd = '';
  String? _selected;
  String _original = '';
  bool _editing = false;
  List<Map<String, dynamic>> _diffLines = <Map<String, dynamic>>[];
  List<Map<String, dynamic>> _history = <Map<String, dynamic>>[];
  String? _hint;

  AppState get _s => widget.state;

  @override
  void initState() {
    super.initState();
    if (widget.initialPath != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _open(widget.initialPath!));
    }
  }

  @override
  void didUpdateWidget(covariant FilePanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.initialPath != null && widget.initialPath != oldWidget.initialPath) {
      _open(widget.initialPath!);
      widget.onPathConsumed?.call();
    }
  }

  @override
  void dispose() {
    _editor.dispose();
    super.dispose();
  }

  core.Workspace? get _ws => _s.workspace;

  List<Map<String, dynamic>> _list() {
    final core.Workspace? ws = _ws;
    if (ws == null) return <Map<String, dynamic>>[];
    try {
      final List<FileSystemEntity> entries = ws.repo.list(_cwd);
      entries.sort((FileSystemEntity a, FileSystemEntity b) {
        final bool da = a is Directory;
        final bool db = b is Directory;
        if (da != db) return da ? -1 : 1;
        return a.path.compareTo(b.path);
      });
      return entries.map((FileSystemEntity e) {
        final String name = e.path.replaceAll('\\', '/').split('/').last;
        final String rel = _cwd.isEmpty ? name : '$_cwd/$name';
        return <String, dynamic>{
          'name': name,
          'path': rel,
          'is_dir': e is Directory,
        };
      }).toList(growable: false);
    } catch (e) {
      return <Map<String, dynamic>>[];
    }
  }

  void _open(String path) {
    final core.Workspace? ws = _ws;
    if (ws == null) return;
    // 目录：进入目录
    final String abs = ws.repo.resolve(path);
    if (FileSystemEntity.isDirectorySync(abs)) {
      setState(() {
        _cwd = path;
        _selected = null;
        _editor.clear();
        _diffLines = <Map<String, dynamic>>[];
        _history = <Map<String, dynamic>>[];
      });
      return;
    }
    try {
      final String content = ws.repo.read(path);
      setState(() {
        _selected = path;
        _original = content;
        _editor.text = content;
        _editing = false;
        _diffLines = <Map<String, dynamic>>[];
        _history = <Map<String, dynamic>>[];
        _hint = null;
      });
    } catch (e) {
      setState(() => _hint = '无法读取：$e');
    }
  }

  Future<void> _save() async {
    final core.Workspace? ws = _ws;
    if (ws == null || _selected == null) return;
    try {
      await ws.writeFile(_selected!, _editor.text,
          reason: 'ui-edit', confirmed: true);
      setState(() {
        _original = _editor.text;
        _hint = '已保存（自动生成版本快照）';
        _editing = false;
      });
    } catch (e) {
      setState(() => _hint = '保存失败：$e');
    }
  }

  void _showDiff() {
    final core.Workspace? ws = _ws;
    if (ws == null) return;
    setState(() {
      _diffLines = ws.diffText(_original, _editor.text);
      _history = <Map<String, dynamic>>[];
    });
  }

  void _showHistory() {
    final core.Workspace? ws = _ws;
    if (ws == null || _selected == null) return;
    setState(() {
      _history = ws.history(_selected!);
      _diffLines = <Map<String, dynamic>>[];
    });
  }

  void _undo() {
    final core.Workspace? ws = _ws;
    if (ws == null || _selected == null) return;
    final String? content = ws.undo(_selected!);
    if (content == null) {
      setState(() => _hint = '没有可撤销的历史版本');
      return;
    }
    _open(_selected!);
    setState(() => _hint = '已撤销到上一版本');
  }

  Future<void> _newFile() async {
    final TextEditingController c = TextEditingController();
    final String? path = await showDialog<String>(
      context: context,
      builder: (BuildContext ctx) => AlertDialog(
        title: const Text('新建文件', style: TextStyle(fontSize: 15)),
        content: SizedBox(
          width: 340,
          child: TextField(
            controller: c,
            autofocus: true,
            decoration: const InputDecoration(
              labelText: '相对项目根的路径',
              hintText: '例如 src/main.dart',
            ),
            onSubmitted: (String v) => Navigator.of(ctx).pop(v.trim()),
          ),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('取消'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.of(ctx).pop(c.text.trim()),
            child: const Text('创建'),
          ),
        ],
      ),
    );
    if (path == null || path.isEmpty) return;
    try {
      _ws?.createFile(path, '');
      _open(path);
    } catch (e) {
      setState(() => _hint = '创建失败：$e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final core.Workspace? ws = _ws;
    if (ws == null) {
      return const Center(
        child: Text('请先打开项目', style: TextStyle(color: AppColors.ink3)),
      );
    }
    final List<Map<String, dynamic>> entries = _list();

    return Column(
      children: <Widget>[
        Expanded(
          child: ListView(
            padding: const EdgeInsets.all(14),
            children: <Widget>[
              _header('项目文件', <Widget>[
                if (_cwd.isNotEmpty)
                  _MiniBtn(
                    label: '返回',
                    onTap: () {
                      final List<String> parts = _cwd.split('/');
                      parts.removeLast();
                      setState(() => _cwd = parts.join('/'));
                    },
                  ),
                _MiniBtn(label: '新建文件', onTap: _newFile),
              ]),
              const SizedBox(height: 8),
              Container(
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(11),
                  border: Border.all(color: AppColors.line),
                ),
                padding: const EdgeInsets.all(4),
                child: entries.isEmpty
                    ? const Padding(
                        padding: EdgeInsets.all(18),
                        child: Center(
                          child: Text('空目录',
                              style: TextStyle(
                                  fontSize: 12, color: AppColors.ink4)),
                        ),
                      )
                    : Column(
                        children: entries.map((Map<String, dynamic> e) {
                          final bool dir = e['is_dir'] == true;
                          return _TreeRow(
                            icon: dir
                                ? Icons.folder_outlined
                                : Icons.description_outlined,
                            iconColor: dir ? AppColors.warn : AppColors.ink3,
                            label: '${e['name']}',
                            selected: _selected == e['path'],
                            onTap: () => _open('${e['path']}'),
                          );
                        }).toList(growable: false),
                      ),
              ),
              if (_hint != null) ...<Widget>[
                const SizedBox(height: 8),
                Text(_hint!,
                    style: const TextStyle(fontSize: 11.5, color: AppColors.ink3)),
              ],
              const SizedBox(height: 14),
              _header(_selected ?? '未选择文件', <Widget>[
                if (_selected != null && _editing)
                  _MiniBtn(label: '保存修改', primary: true, onTap: _save),
                if (_selected != null && !_editing)
                  _MiniBtn(
                      label: '编辑', onTap: () => setState(() => _editing = true)),
                if (_selected != null)
                  _MiniBtn(label: '差异', onTap: _showDiff),
                if (_selected != null)
                  _MiniBtn(label: '历史', onTap: _showHistory),
                if (_selected != null)
                  _MiniBtn(label: '撤销', onTap: _undo),
              ]),
              const SizedBox(height: 8),
              if (_selected == null)
                Container(
                  padding: const EdgeInsets.symmetric(vertical: 26),
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: AppColors.bgSubtle,
                    borderRadius: BorderRadius.circular(11),
                    border: Border.all(color: AppColors.line),
                  ),
                  child: const Text(
                    '选择文件查看带高亮的内容',
                    style: TextStyle(fontSize: 12, color: AppColors.ink4),
                  ),
                )
              else if (_editing)
                TextField(
                  controller: _editor,
                  maxLines: null,
                  minLines: 12,
                  style: const TextStyle(
                    fontFamily: 'monospace',
                    fontSize: 12,
                    height: 1.6,
                    color: AppColors.mono,
                  ),
                  decoration: const InputDecoration(
                    contentPadding: EdgeInsets.all(12),
                    fillColor: AppColors.bgSubtle,
                  ),
                )
              else
                Container(
                  width: double.infinity,
                  constraints: const BoxConstraints(maxHeight: 320),
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: AppColors.bgSubtle,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: AppColors.line),
                  ),
                  child: SingleChildScrollView(
                    child: SelectableText.rich(
                      TextSpan(
                        children: core.DartHighlighter.tokenize(_editor.text)
                            .map((core.CodeToken t) => TextSpan(
                                  text: t.text,
                                  style: TextStyle(
                                    fontFamily: 'monospace',
                                    fontSize: 12,
                                    height: 1.6,
                                    color: _tokenColor(t.kind),
                                  ),
                                ))
                            .toList(growable: false),
                      ),
                    ),
                  ),
                ),
              if (_diffLines.isNotEmpty) ...<Widget>[
                const SizedBox(height: 14),
                _header('与已保存版本的差异', const <Widget>[]),
                const SizedBox(height: 6),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: AppColors.line),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: _diffLines.map((Map<String, dynamic> d) {
                      final String type = '${d['type']}';
                      final Color bg = type == '+'
                          ? AppColors.okSoft
                          : type == '-'
                              ? AppColors.errSoft
                              : Colors.transparent;
                      final Color fg = type == '+'
                          ? AppColors.ok
                          : type == '-'
                              ? AppColors.err
                              : AppColors.ink3;
                      return Container(
                        color: bg,
                        width: double.infinity,
                        padding: const EdgeInsets.symmetric(
                            horizontal: 5, vertical: 1),
                        child: Text(
                          '$type ${d['text']}',
                          style: TextStyle(
                            fontFamily: 'monospace',
                            fontSize: 11.5,
                            color: fg,
                          ),
                        ),
                      );
                    }).toList(growable: false),
                  ),
                ),
              ],
              if (_history.isNotEmpty) ...<Widget>[
                const SizedBox(height: 14),
                _header('历史版本', const <Widget>[]),
                const SizedBox(height: 6),
                ..._history.asMap().entries.map((MapEntry<int, Map<String, dynamic>> e) {
                  return Container(
                    margin: const EdgeInsets.only(bottom: 5),
                    padding: const EdgeInsets.symmetric(
                        horizontal: 10, vertical: 7),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: AppColors.line),
                    ),
                    child: Row(
                      children: <Widget>[
                        Expanded(
                          child: Text(
                            '#${e.key} · ${e.value['reason'] ?? ''} · ${e.value['at'] ?? ''}',
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                                fontSize: 11.5, color: AppColors.ink3),
                          ),
                        ),
                        Text(
                          '${e.value['bytes']} B',
                          style: const TextStyle(
                              fontSize: 11, color: AppColors.ink4),
                        ),
                      ],
                    ),
                  );
                }),
              ],
            ],
          ),
        ),
        SizedBox(height: 150, child: TerminalPanel(state: widget.state)),
      ],
    );
  }

  Widget _header(String title, List<Widget> actions) {
    return Row(
      children: <Widget>[
        Expanded(
          child: Text(
            title,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w700,
              color: AppColors.ink4,
              letterSpacing: 0.4,
            ),
          ),
        ),
        ...actions,
      ],
    );
  }

  Color _tokenColor(core.TokenKind kind) {
    switch (kind) {
      case core.TokenKind.keyword:
        return const Color(0xFF7C3AED);
      case core.TokenKind.string:
        return const Color(0xFF15803D);
      case core.TokenKind.comment:
        return const Color(0xFF9CA3AF);
      case core.TokenKind.number:
        return const Color(0xFFB45309);
      case core.TokenKind.annotation:
        return const Color(0xFF0369A1);
      case core.TokenKind.plain:
        return const Color(0xFF1F2937);
    }
  }
}

class _TreeRow extends StatelessWidget {
  final IconData icon;
  final Color iconColor;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  const _TreeRow({
    required this.icon,
    required this.iconColor,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: selected ? AppColors.accentSoft : Colors.transparent,
      borderRadius: BorderRadius.circular(7),
      child: InkWell(
        borderRadius: BorderRadius.circular(7),
        hoverColor: AppColors.bgHover,
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7),
          child: Row(
            children: <Widget>[
              Icon(icon, size: 15, color: iconColor),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  label,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontFamily: 'monospace',
                    fontSize: 12,
                    color: selected ? AppColors.accent : AppColors.ink2,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _MiniBtn extends StatelessWidget {
  final String label;
  final VoidCallback onTap;
  final bool primary;
  const _MiniBtn({required this.label, required this.onTap, this.primary = false});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(left: 5),
      child: Material(
        color: primary ? AppColors.accent : AppColors.bgMuted,
        borderRadius: BorderRadius.circular(7),
        child: InkWell(
          borderRadius: BorderRadius.circular(7),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4.5),
            child: Text(
              label,
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: primary ? FontWeight.w600 : FontWeight.w500,
                color: primary ? Colors.white : AppColors.ink2,
              ),
            ),
          ),
        ),
      ),
    );
  }
}