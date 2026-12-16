import 'package:material_ui/material_ui.dart';
import 'package:forgeai_core/forgeai_core.dart' as core;
import '../../state/app_state.dart';
import '../../theme.dart';
import 'terminal_panel.dart';

/// 文件面板：递归懒加载文件树 + 高亮/编辑切换视图 + 确认保存 + 差异/历史/撤销 + 日志。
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
  final List<Map<String, dynamic>> _root = <Map<String, dynamic>>[];
  final Map<String, List<Map<String, dynamic>>> _children =
      <String, List<Map<String, dynamic>>>{};
  final Set<String> _expanded = <String>{};
  final Set<String> _loading = <String>{};
  bool _treeLoading = false;
  String? _treeError;

  String? _selected;
  String _original = '';
  bool _editing = false;
  bool _saving = false;
  List<Map<String, dynamic>> _diffLines = <Map<String, dynamic>>[];
  List<Map<String, dynamic>> _history = <Map<String, dynamic>>[];
  String? _hint;
  bool _hintError = false;
  bool _wasRemote = false;

  AppState get _s => widget.state;

  @override
  void initState() {
    super.initState();
    _wasRemote = _s.isRemote;
    _loadTree();
    if (widget.initialPath != null) {
      WidgetsBinding.instance
          .addPostFrameCallback((_) => _open(widget.initialPath!));
    }
  }

  @override
  void didUpdateWidget(covariant FilePanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_s.isRemote != _wasRemote) {
      _wasRemote = _s.isRemote;
      _selected = null;
      _editing = false;
      _original = '';
      _editor.clear();
      _diffLines = <Map<String, dynamic>>[];
      _history = <Map<String, dynamic>>[];
      _hint = null;
      _expanded.clear();
      _loadTree();
    }
    if (widget.initialPath != null &&
        widget.initialPath != oldWidget.initialPath) {
      _open(widget.initialPath!);
      widget.onPathConsumed?.call();
    }
  }

  @override
  void dispose() {
    _editor.dispose();
    super.dispose();
  }

  void _setHint(String? text, {bool error = false}) {
    if (!mounted) return;
    setState(() {
      _hint = text;
      _hintError = error;
    });
  }

  /// 从项目根重新加载目录树（已展开的目录会重新拉取）。
  Future<void> _loadTree() async {
    if (!mounted) return;
    setState(() {
      _treeLoading = true;
      _treeError = null;
    });
    try {
      final List<Map<String, dynamic>> root = await _s.fsList('');
      _root
        ..clear()
        ..addAll(root);
      _children.clear();
      final List<String> dirs = _expanded.toList();
      for (final String dir in dirs) {
        try {
          _children[dir] = await _s.fsList(dir);
        } catch (_) {
          _expanded.remove(dir);
        }
      }
      if (!mounted) return;
      setState(() => _treeLoading = false);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _treeLoading = false;
        _treeError = _errText(e);
      });
    }
  }

  String _errText(Object e) {
    final String raw = e.toString();
    return raw.replaceFirst(RegExp(r'^\w*Exception:?\s*'), '');
  }

  Future<void> _toggleDir(String path) async {
    if (_expanded.contains(path)) {
      setState(() => _expanded.remove(path));
      return;
    }
    setState(() {
      _expanded.add(path);
      _loading.add(path);
    });
    try {
      final List<Map<String, dynamic>> items = await _s.fsList(path);
      _children[path] = items;
    } catch (e) {
      _expanded.remove(path);
      _setHint('无法打开目录：${_errText(e)}', error: true);
    } finally {
      _loading.remove(path);
      if (mounted) setState(() {});
    }
  }

  /// 展开 path 的所有父目录并定位文件（文件树逐级显示）。
  Future<void> _reveal(String path) async {
    final List<String> parts =
        path.split('/').where((String p) => p.isNotEmpty).toList();
    if (parts.length <= 1) return;
    final List<String> dirs = <String>[];
    for (int i = 1; i < parts.length; i++) {
      dirs.add(parts.sublist(0, i).join('/'));
    }
    for (final String dir in dirs) {
      if (!_expanded.contains(dir)) {
        try {
          _children[dir] = await _s.fsList(dir);
        } catch (_) {
          break;
        }
        _expanded.add(dir);
      } else if (!_children.containsKey(dir)) {
        try {
          _children[dir] = await _s.fsList(dir);
        } catch (_) {}
      }
    }
    if (mounted) setState(() {});
  }

  Future<void> _open(String path) async {
    final String clean =
        path.replaceAll('\\', '/').replaceAll(RegExp(r'^/+'), '');
    if (clean.isEmpty) return;
    await _reveal(clean);
    try {
      final String content = await _s.fsRead(clean);
      if (!mounted) return;
      setState(() {
        _selected = clean;
        _original = content;
        _editor.text = content;
        _editing = false;
        _diffLines = <Map<String, dynamic>>[];
        _history = <Map<String, dynamic>>[];
        _hint = null;
        _hintError = false;
      });
    } catch (e) {
      _setHint('无法读取：${_errText(e)}', error: true);
    }
  }

  Future<void> _save() async {
    final String? path = _selected;
    if (path == null || _saving) return;
    setState(() => _saving = true);
    try {
      // 本地与远程都会在覆盖已有文件前弹出确认框。
      await _s.fsWrite(path, _editor.text);
      if (!mounted) return;
      setState(() {
        _original = _editor.text;
        _editing = false;
        _saving = false;
        _hint = '已保存（自动生成版本快照）';
        _hintError = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _hint = '保存失败：${_errText(e)}';
        _hintError = true;
      });
    }
  }

  Future<void> _showDiff() async {
    if (_selected == null) return;
    try {
      final List<Map<String, dynamic>> lines =
          await _s.fsDiff(_original, _editor.text);
      if (!mounted) return;
      setState(() {
        _diffLines = lines;
        _history = <Map<String, dynamic>>[];
        _hintError = false;
      });
    } catch (e) {
      _setHint('差异计算失败：${_errText(e)}', error: true);
    }
  }

  Future<void> _showHistory() async {
    final String? path = _selected;
    if (path == null) return;
    try {
      final List<Map<String, dynamic>> list = await _s.fsHistory(path);
      if (!mounted) return;
      setState(() {
        _history = list;
        _diffLines = <Map<String, dynamic>>[];
        _hintError = false;
      });
    } catch (e) {
      _setHint('读取历史失败：${_errText(e)}', error: true);
    }
  }

  Future<void> _undo() async {
    final String? path = _selected;
    if (path == null) return;
    try {
      final String? content = await _s.fsUndo(path);
      if (content == null) {
        _setHint('没有可撤销的历史版本');
        return;
      }
      if (!mounted) return;
      if (_s.isRemote) {
        await _open(path);
      }
      if (!mounted) return;
      setState(() {
        _hint = '已撤销到上一版本';
        _hintError = false;
      });
      if (!_s.isRemote) await _open(path);
    } catch (e) {
      _setHint('撤销失败：${_errText(e)}', error: true);
    }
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
      await _s.fsCreate(path);
      await _loadTree();
      await _open(path);
      _setHint('已创建 $path');
    } catch (e) {
      _setHint('创建失败：${_errText(e)}', error: true);
    }
  }

  List<Widget> _buildTreeRows(List<Map<String, dynamic>> entries, int depth) {
    final List<Widget> rows = <Widget>[];
    for (final Map<String, dynamic> e in entries) {
      final bool dir = e['is_dir'] == true;
      final String path = (e['path'] ?? '').toString();
      final bool open = dir && _expanded.contains(path);
      rows.add(_TreeRow(
        key: ValueKey<String>('tree-$path'),
        icon: dir
            ? (open ? Icons.folder_open_rounded : Icons.folder_outlined)
            : Icons.description_outlined,
        iconColor: dir ? AppColors.warn : AppColors.ink3,
        label: (e['name'] ?? path).toString(),
        depth: depth,
        expandable: dir,
        expanded: open,
        loading: _loading.contains(path),
        selected: _selected == path,
        onTap: () => dir ? _toggleDir(path) : _open(path),
      ));
      if (dir && open) {
        final List<Map<String, dynamic>>? kids = _children[path];
        if (kids == null) {
          rows.add(_TreePlaceholder(text: '加载中…', depth: depth + 1));
        } else if (kids.isEmpty) {
          rows.add(_TreePlaceholder(text: '空目录', depth: depth + 1));
        } else {
          rows.addAll(_buildTreeRows(kids, depth + 1));
        }
      }
    }
    return rows;
  }

  @override
  Widget build(BuildContext context) {
    final List<Widget> treeRows = _buildTreeRows(_root, 0);

    return Column(
      children: <Widget>[
        Expanded(
          child: ListView(
            padding: const EdgeInsets.all(14),
            children: <Widget>[
              _header('项目文件', <Widget>[
                _MiniBtn(label: '刷新', onTap: _loadTree),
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
                child: _treeLoading && _root.isEmpty
                    ? const _TreePlaceholder(text: '加载中…', depth: 0)
                    : _treeError != null
                        ? _TreePlaceholder(text: _treeError!, depth: 0)
                        : treeRows.isEmpty
                            ? const _TreePlaceholder(text: '空目录', depth: 0)
                            : Column(children: treeRows),
              ),
              if (_hint != null) ...<Widget>[
                const SizedBox(height: 8),
                Text(
                  _hint!,
                  style: TextStyle(
                    fontSize: 11.5,
                    color: _hintError ? AppColors.err : AppColors.ink3,
                  ),
                ),
              ],
              const SizedBox(height: 14),
              _header(_selected ?? '未选择文件', <Widget>[
                if (_selected != null && _editing) ...<Widget>[
                  _MiniBtn(
                      label: _saving ? '保存中…' : '保存修改',
                      primary: true,
                      onTap: _saving ? null : _save),
                  _MiniBtn(
                      label: '取消编辑',
                      onTap: () => setState(() {
                            _editing = false;
                            _editor.text = _original;
                          })),
                ],
                if (_selected != null && !_editing)
                  _MiniBtn(
                      label: '编辑',
                      onTap: () => setState(() {
                            _editor.text = _original;
                            _editing = true;
                          })),
                if (_selected != null) _MiniBtn(label: '差异', onTap: _showDiff),
                if (_selected != null)
                  _MiniBtn(label: '历史', onTap: _showHistory),
                if (_selected != null) _MiniBtn(label: '撤销', onTap: _undo),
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
                  onChanged: (_) => setState(() {}),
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
                        children: core.DartHighlighter.tokenize(_original)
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
                ..._history
                    .asMap()
                    .entries
                    .map((MapEntry<int, Map<String, dynamic>> e) {
                  return Container(
                    margin: const EdgeInsets.only(bottom: 5),
                    padding:
                        const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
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

class _TreePlaceholder extends StatelessWidget {
  final String text;
  final int depth;
  const _TreePlaceholder({required this.text, required this.depth});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(left: 10 + depth * 14.0, top: 7, bottom: 7),
      child: Align(
        alignment: Alignment.centerLeft,
        child: Text(text,
            style: const TextStyle(fontSize: 11.5, color: AppColors.ink4)),
      ),
    );
  }
}

class _TreeRow extends StatelessWidget {
  final IconData icon;
  final Color iconColor;
  final String label;
  final int depth;
  final bool expandable;
  final bool expanded;
  final bool loading;
  final bool selected;
  final VoidCallback onTap;

  const _TreeRow({
    super.key,
    required this.icon,
    required this.iconColor,
    required this.label,
    this.depth = 0,
    this.expandable = false,
    this.expanded = false,
    this.loading = false,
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
          padding: EdgeInsets.only(
              left: 4 + depth * 14.0, right: 8, top: 6.5, bottom: 6.5),
          child: Row(
            children: <Widget>[
              SizedBox(
                width: 16,
                child: expandable
                    ? (loading
                        ? const SizedBox(
                            width: 10,
                            height: 10,
                            child: CircularProgressIndicator(strokeWidth: 1.4))
                        : Icon(
                            expanded
                                ? Icons.expand_more_rounded
                                : Icons.chevron_right_rounded,
                            size: 15,
                            color: AppColors.ink4,
                          ))
                    : null,
              ),
              Icon(icon, size: 15, color: iconColor),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  label,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontFamily: 'monospace',
                    fontSize: 12,
                    fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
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
  final VoidCallback? onTap;
  final bool primary;
  const _MiniBtn({required this.label, this.onTap, this.primary = false});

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
