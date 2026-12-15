import 'package:material_ui/material_ui.dart';
import 'package:forgeai_core/forgeai_core.dart' as core;
import '../../state/app_state.dart';

/// 文件/代码区：展示当前项目根目录文件，提供差异入口提示。
class FilePanel extends StatelessWidget {
  final AppState state;
  const FilePanel({super.key, required this.state});

  @override
  Widget build(BuildContext context) {
    final project = state.projects.active;
    if (project == null) {
      return const Center(child: Text('请先创建或打开项目。'));
    }
    final policy = core.PermissionPolicy()..grant(core.Permission.read);
    final repo = core.FileRepository(
        project: project, policy: policy, logger: state.logger);
    final List<FileSystemEntityLike> files = repo
        .list()
        .map((e) => FileSystemEntityLike(e.path.split(RegExp(r'[\\/]')).last))
        .toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.all(8),
          child: Text('项目: ${project.name}  ·  ${project.rootPath}',
              style: const TextStyle(fontWeight: FontWeight.bold)),
        ),
        Expanded(
          child: ListView.builder(
            itemCount: files.length,
            itemBuilder: (context, i) => ListTile(
              dense: true,
              leading: const Icon(Icons.insert_drive_file, size: 16),
              title: Text(files[i].name),
            ),
          ),
        ),
        const Padding(
          padding: EdgeInsets.all(8),
          child: Text('修改前自动备份，可在任务详情查看差异与回退版本。',
              style: TextStyle(fontSize: 12, color: Colors.grey)),
        ),
      ],
    );
  }
}

class FileSystemEntityLike {
  final String name;
  FileSystemEntityLike(this.name);
}
