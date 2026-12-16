/// 项目管理：创建/打开/保存/关闭/切换项目。

import 'dart:io';

import '../tools/logger.dart';
import 'project.dart';

class ProjectManager {
  final Logger logger;
  final Map<String, Project> _projects = <String, Project>{};
  String? _activeId;

  ProjectManager({required this.logger});

  Project create(
      {required String id, required String name, required String rootPath}) {
    final Directory dir = Directory(rootPath);
    if (!dir.existsSync()) dir.createSync(recursive: true);
    final Project p = Project(id: id, name: name, rootPath: rootPath);
    _projects[id] = p;
    _activeId = id;
    logger.info('project', 'created $name');
    return p;
  }

  Project open(Project project) {
    final Directory dir = Directory(project.rootPath);
    if (!dir.existsSync()) throw StateError('项目目录不存在: ${project.rootPath}');
    _projects[project.id] = project;
    _activeId = project.id;
    logger.info('project', 'opened ${project.name}');
    return project;
  }

  void close(String id) {
    _projects.remove(id);
    if (_activeId == id) _activeId = null;
  }

  void switchTo(String id) {
    if (!_projects.containsKey(id)) throw StateError('项目不存在: $id');
    _activeId = id;
  }

  void markSaved(String id) {
    final Project? p = _projects[id];
    if (p != null) p.savedAt = DateTime.now();
  }

  Project? get active => _activeId == null ? null : _projects[_activeId];

  List<Project> get all => _projects.values.toList(growable: false);
}
