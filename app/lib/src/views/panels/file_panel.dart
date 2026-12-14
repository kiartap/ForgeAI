import 'dart:io';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../state/app_state.dart';

/// Files/code area: browse the project directory, view files and diffs (2.2).
class FilePanel extends StatefulWidget {
  const FilePanel({super.key});

  @override
  State<FilePanel> createState() => _FilePanelState();
}

class _FilePanelState extends State<FilePanel> {
  String? _selected;
  String _content = '';
  String? _diff;

  Future<void> _load(String path) async {
    try {
      final file = File(path);
      final text = await file.readAsString();
      setState(() {
        _selected = path;
        _content = text;
      });
      final backup = File('$path.bak');
      if (backup.existsSync()) {
        final orig = await backup.readAsString();
        setState(() => _diff = _simpleDiff(orig, text));
      } else {
        setState(() => _diff = null);
      }
    } catch (e) {
      setState(() {
        _selected = path;
        _content = '读取失败: $e';
        _diff = null;
      });
    }
  }

  /// Minimal line diff for UI display (full diff engine later).
  String _simpleDiff(String a, String b) {
    final al = a.split('\n');
    final bl = b.split('\n');
    final buf = StringBuffer();
    for (var i = 0; i < al.length; i++) {
      if (i < bl.length && al[i] != bl[i]) {
        buf.writeln('- ${al[i]}');
        buf.writeln('+ ${bl[i]}');
      }
    }
    if (bl.length > al.length) {
      for (var i = al.length; i < bl.length; i++) {
        buf.writeln('+ ${bl[i]}');
      }
    }
    return buf.toString();
  }

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final root = state.projectRoot;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.all(8),
          child: Row(
            children: [
              Text('文件', style: Theme.of(context).textTheme.titleSmall),
              const Spacer(),
              if (root == null)
                TextButton(
                  onPressed: () {
                    // Placeholder: host wires directory picker (3.1 Android SAF).
                    state.setProject('/tmp/forgeai-project');
                  },
                  child: const Text('打开项目'),
                )
              else
                Text(root!, style: const TextStyle(fontSize: 11), overflow: TextOverflow.ellipsis),
            ],
          ),
        ),
        if (root != null) ...[
          Expanded(
            child: FutureBuilder<List<FileSystemEntity>>(
              future: Directory(root!).list().toList(),
              builder: (context, snap) {
                if (!snap.hasData) return const Center(child: CircularProgressIndicator());
                final items = snap.data!;
                return ListView.builder(
                  itemCount: items.length,
                  itemBuilder: (context, i) {
                    final item = items[i];
                    final name = item.path.split('/').last;
                    return ListTile(
                      dense: true,
                      leading: Icon(item is Directory ? Icons.folder : Icons.description_outlined, size: 16),
                      title: Text(name, style: const TextStyle(fontSize: 12)),
                      onTap: () => _load(item.path),
                    );
                  },
                );
              },
            ),
          ),
          const Divider(height: 1),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (_diff != null)
                  Padding(
                    padding: const EdgeInsets.all(4),
                    child: Text('差异预览', style: Theme.of(context).textTheme.labelSmall),
                  ),
                Expanded(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.all(8),
                    child: SelectableText(
                      _diff ?? _content,
                      style: const TextStyle(fontFamily: 'monospace', fontSize: 11),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ] else
          const Expanded(child: Center(child: Text('未打开项目'))),
      ],
    );
  }
}