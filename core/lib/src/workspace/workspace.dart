/// 工作区：把当前项目的文件仓储、版本库、差异引擎与权限确认打包成统一上下文。
///
/// Agent 的代码编写工具、Web API、UI 都通过它操作文件，保证：
///  - 路径沙箱一致（FileRepository）
///  - 修改前自动快照（VersionStore）
///  - 覆盖/删除需二次确认（PermissionPolicy）
///  - 差异可查看、可撤销/回退（DiffEngine + VersionStore）

import 'dart:io';

import '../project/diff.dart';
import '../project/file_repository.dart';
import '../project/project.dart';
import '../security/permission_policy.dart';
import '../tools/logger.dart';

class Workspace {
  final Project project;
  final FileRepository repo;
  final VersionStore versions;
  final DiffEngine diff;
  final PermissionPolicy policy;
  final Logger logger;

  /// 危险操作确认回调：由宿主（Web/UI）注入。返回 true 表示用户已确认。
  final Future<bool> Function(String path, String op, String detail)?
      requestConfirm;

  Workspace({
    required this.project,
    required this.policy,
    required this.logger,
    this.requestConfirm,
  })  : repo = FileRepository(project: project, policy: policy, logger: logger),
        versions = VersionStore(
            repo: FileRepository(
                project: project, policy: policy, logger: logger),
            logger: logger),
        diff = DiffEngine();

  /// 新建文件（已存在则拒绝）。
  Map<String, dynamic> createFile(String path, String content) {
    repo.create(path, content: content);
    logger.info('workspace', 'created $path');
    return <String, dynamic>{
      'path': path,
      'created': true,
      'bytes': content.length
    };
  }

  /// 写文件：修改前快照；若覆盖已有文件需确认；返回差异。
  Future<Map<String, dynamic>> writeFile(
    String path,
    String content, {
    String reason = 'ai-edit',
    bool confirmed = false,
  }) async {
    final String abs = repo.resolve(path);
    final bool exists = File(abs).existsSync();
    final String before = exists ? repo.read(path) : '';
    if (exists && !confirmed) {
      final Future<bool> Function(String, String, String)? confirm =
          requestConfirm;
      final bool ok = confirm == null
          ? false
          : await confirm(path, 'overwrite', '覆盖已有文件: $path');
      if (!ok) {
        throw FileAccessException('覆盖文件未获用户确认: $path');
      }
    }
    versions.snapshot(path, reason: reason);
    repo.write(path, content, confirmed: true);
    final List<DiffLine> changes = diff.diff(before, content);
    logger.info('workspace', 'wrote $path (${changes.length} diff lines)');
    return <String, dynamic>{
      'path': path,
      'written': true,
      'before': before,
      'after': content,
      'diff': changes
          .map(
              (DiffLine d) => <String, dynamic>{'type': d.type, 'text': d.text})
          .toList(),
    };
  }

  /// 删除文件：需确认。
  Future<Map<String, dynamic>> deleteFile(String path,
      {bool confirmed = false}) async {
    final String abs = repo.resolve(path);
    if (!File(abs).existsSync()) {
      throw FileAccessException('文件不存在: $path');
    }
    if (!confirmed) {
      final Future<bool> Function(String, String, String)? confirm =
          requestConfirm;
      final bool ok = confirm == null
          ? false
          : await confirm(path, 'delete', '删除文件: $path');
      if (!ok) throw FileAccessException('删除未获用户确认: $path');
    }
    versions.snapshot(path, reason: 'before-delete');
    repo.delete(path, confirmed: true);
    return <String, dynamic>{'path': path, 'deleted': true};
  }

  /// 撤销最近一次修改。
  String? undo(String path) => versions.undo(path);

  /// 回退到指定版本。
  String? rollback(String path, int index) => versions.rollback(path, index);

  /// 查看某文件历史版本。
  List<Map<String, dynamic>> history(String path) => versions
      .history(path)
      .map((FileVersion v) => <String, dynamic>{
            'at': v.at.toIso8601String(),
            'reason': v.reason,
            'bytes': v.content.length,
          })
      .toList();

  /// 查看文件差异（传入新旧内容）。
  List<Map<String, dynamic>> diffText(String before, String after) => diff
      .diff(before, after)
      .map((DiffLine d) => <String, dynamic>{'type': d.type, 'text': d.text})
      .toList();
}
