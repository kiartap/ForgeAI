import 'package:material_ui/material_ui.dart';
import 'package:forgeai_core/forgeai_core.dart' as core;
import '../../state/app_state.dart';

/// 文件/代码区：展示项目文件，点击文件查看带基础语法高亮的源码。
class FilePanel extends StatefulWidget {
  final AppState state;
  const FilePanel({super.key, required this.state});

  @override
  State<FilePanel> createState() => _FilePanelState();
}

class _FilePanelState extends State<FilePanel> {
  String? _selected;
  String _content = '';

  core.FileRepository? get _repo {
    final project = widget.state.projects.active;
    if (project == null) return null;
    return core.FileRepository(
      project: project,
      policy: core.PermissionPolicy()..grant(core.Permission.read),
      logger: widget.state.logger,
    );
  }

  static const Map<core.TokenKind, Color> _colors = <core.TokenKind, Color>{
    core.TokenKind.keyword: Color(0xFFC586F0),
    core.TokenKind.string: Color(0xFF9ECE6A),
    core.TokenKind.comment: Color(0xFF6B7A8F),
    core.TokenKind.number: Color(0xFFE5C07B),
    core.TokenKind.annotation: Color(0xFF7DCFFF),
    core.TokenKind.plain: Color(0xFFE6E8EC),
  };

  void _open(String name) {
    final repo = _repo;
    if (repo == null) return;
    try {
      final text = repo.read(name);
      setState(() {
        _selected = name;
        _content = text;
      });
    } catch (e) {
      setState(() {
        _selected = name;
        _content = '（无法读取：$e）';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final project = widget.state.projects.active;
    if (project == null) {
      return const Center(child: Text('请先创建或打开项目。'));
    }
    final repo = _repo!;
    final List<String> files = repo
        .list()
        .map((e) => e.path.split(RegExp(r'[\\/]')).last)
        .toList();

    return Row(
      children: [
        SizedBox(
          width: 200,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.all(8),
                child: Text('项目: ${project.name}',
                    style: const TextStyle(fontWeight: FontWeight.bold)),
              ),
              Expanded(
                child: ListView.builder(
                  itemCount: files.length,
                  itemBuilder: (context, i) => ListTile(
                    dense: true,
                    selected: _selected == files[i],
                    leading: const Icon(Icons.insert_drive_file, size: 16),
                    title: Text(files[i]),
                    onTap: () => _open(files[i]),
                  ),
                ),
              ),
            ],
          ),
        ),
        Expanded(
          child: _selected == null
              ? const Center(child: Text('点击左侧文件查看内容（含语法高亮）。'))
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Padding(
                      padding: const EdgeInsets.all(8),
                      child: Text(_selected!,
                          style: const TextStyle(fontWeight: FontWeight.bold)),
                    ),
                    Expanded(
                      child: SingleChildScrollView(
                        padding: const EdgeInsets.all(8),
                        child: SelectableText.rich(
                          TextSpan(
                            children: core.DartHighlighter.tokenize(_content)
                                .map((t) => TextSpan(
                                      text: t.text,
                                      style: TextStyle(
                                        fontFamily: 'monospace',
                                        color: _colors[t.kind],
                                      ),
                                    ))
                                .toList(growable: false),
                          ),
                        ),
                      ),
                    ),
                    const Padding(
                      padding: EdgeInsets.all(8),
                      child: Text('修改前自动备份，可在任务详情查看差异与回退版本。',
                          style: TextStyle(fontSize: 12, color: Colors.grey)),
                    ),
                  ],
                ),
        ),
      ],
    );
  }
}
