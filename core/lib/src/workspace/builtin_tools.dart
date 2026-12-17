/// 宿主内置工具：把工作区能力注册成可供模型 function calling 调用的工具。
///
/// 作用：所有角色的子 Agent（search / terminal / build / test / code / review）
/// 都拥有读写文件、搜索、执行命令的真实手段，而不是空转返回成功。
///
/// 安全：复用 Workspace / FileRepository 的路径沙箱与版本快照；写入、删除、
/// 执行命令受 [PermissionPolicy] 与可选确认回调约束。

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../plugins/agent_tool_registry.dart';
import '../runtime/cancellation.dart';
import '../project/repo_map.dart';
import '../terminal/toolchain.dart';
import '../security/permission_policy.dart';
import '../terminal/terminal_shell.dart';
import '../workspace/workspace.dart';
import 'media_tools.dart';

/// 命令输出截断上限（字符），避免撑爆模型上下文。
const int _maxOutputChars = 12000;

/// 向 [registry] 注册宿主内置工具。
///
/// - [workspace]：工具操作的工作区（必填）。
/// - [policy]：权限策略；未授予 read/write/terminal 时对应工具不可用。
/// - [confirmTerminal]：可选，执行终端命令前的二次确认回调。
void registerBuiltinTools(
  AgentToolRegistry registry, {
  required Workspace workspace,
  PermissionPolicy? policy,
  Future<bool> Function(String command, String reason)? confirmTerminal,
}) {
  bool allowed(Permission p) => policy == null || policy.has(p);
  void require(Permission p) {
    if (!allowed(p)) {
      throw StateError('permission_denied: ${p.wireName}');
    }
  }

  registry.registerLocal(
    name: 'fs.list',
    description: '列出项目内某个目录的文件与子目录。path 为相对项目根的路径，省略表示根目录。',
    inputSchema: <String, dynamic>{
      'type': 'object',
      'properties': <String, dynamic>{
        'path': <String, dynamic>{'type': 'string', 'description': '相对路径，默认空'},
      },
    },
    handler: (Map<String, dynamic> args, {CancelToken? cancel}) async {
      require(Permission.read);
      final String rel = (args['path'] as String?) ?? '';
      final List<Map<String, dynamic>> items =
          workspace.repo.list(rel).map((FileSystemEntity e) {
        final String name = e.path.replaceAll('\\', '/').split('/').last;
        return <String, dynamic>{
          'name': name,
          'path': rel.isEmpty ? name : '$rel/$name',
          'is_dir': e is Directory,
        };
      }).toList(growable: false);
      return <String, dynamic>{'items': items, 'count': items.length};
    },
  );

  registry.registerLocal(
    name: 'fs.read',
    description: '读取项目内文本文件的完整内容，返回 content 与 bytes。'
        '看文本一律用这个，不要用 terminal.run 拼 cat/head/tail。'
        '不确定文件在哪先 fs.list 或 fs.search。',
    inputSchema: <String, dynamic>{
      'type': 'object',
      'properties': <String, dynamic>{
        'path': <String, dynamic>{'type': 'string', 'description': '相对项目根的路径'},
      },
      'required': <String>['path'],
    },
    handler: (Map<String, dynamic> args, {CancelToken? cancel}) async {
      require(Permission.read);
      final String path = _requireString(args, 'path');
      final String content = workspace.repo.read(path);
      return <String, dynamic>{
        'path': path,
        'content': content.length > _maxOutputChars
            ? '${content.substring(0, _maxOutputChars)}…（已截断）'
            : content,
        'bytes': content.length,
      };
    },
  );

  registry.registerLocal(
    name: 'fs.search',
    description: '按文本内容在项目里搜，返回 path:line 与命中行，用来定位文件与符号。'
        '找文件内容用这个，不要用 terminal.run 跑 grep/rg。只找文件名用 fs.list。',
    inputSchema: <String, dynamic>{
      'type': 'object',
      'properties': <String, dynamic>{
        'query': <String, dynamic>{'type': 'string', 'description': '要搜索的文本'},
        'max_results': <String, dynamic>{
          'type': 'integer',
          'description': '最多返回条数'
        },
      },
      'required': <String>['query'],
    },
    handler: (Map<String, dynamic> args, {CancelToken? cancel}) async {
      require(Permission.read);
      final String query = _requireString(args, 'query');
      final int max = (args['max_results'] as num?)?.toInt() ?? 100;
      return <String, dynamic>{
        'query': query,
        'hits': workspace.repo.search(query, maxResults: max),
      };
    },
  );

  registry.registerLocal(
    name: 'fs.create',
    description: '在项目内新建文件并写入完整内容。文件已存在时会失败，请改用 fs.write。'
        '必须同时传 path（项目内相对路径）与 content；只传 content 会直接报错。',
    inputSchema: <String, dynamic>{
      'type': 'object',
      'properties': <String, dynamic>{
        'path': <String, dynamic>{
          'type': 'string',
          'description': '项目内相对路径，必填，例如 lib/main.dart',
          'example': 'lib/main.dart',
        },
        'content': <String, dynamic>{
          'type': 'string',
          'description': '文件完整内容，必填',
        },
      },
      'required': <String>['path', 'content'],
    },
    handler: (Map<String, dynamic> args, {CancelToken? cancel}) async {
      require(Permission.write);
      final String path = _requireString(args, 'path');
      final Map<String, dynamic> out =
          workspace.createFile(path, (args['content'] as String?) ?? '');
      RepoMapBuilder.invalidate(workspace.project.rootPath);
      return out;
    },
  );

  registry.registerLocal(
    name: 'fs.write',
    description: '写入或覆盖项目内的文件（修改前自动生成版本快照，可撤销）。'
        '必须同时传 path（项目内相对路径）与 content；只传 content 会直接报错。',
    inputSchema: <String, dynamic>{
      'type': 'object',
      'properties': <String, dynamic>{
        'path': <String, dynamic>{
          'type': 'string',
          'description': '项目内相对路径，必填，例如 lib/main.dart',
          'example': 'lib/main.dart',
        },
        'content': <String, dynamic>{
          'type': 'string',
          'description': '完整文件内容，必填',
        },
      },
      'required': <String>['path', 'content'],
    },
    handler: (Map<String, dynamic> args, {CancelToken? cancel}) async {
      require(Permission.write);
      final String path = _requireString(args, 'path');
      final Map<String, dynamic> r = await workspace.writeFile(
        path,
        (args['content'] as String?) ?? '',
        reason: 'agent-tool-edit',
        // 修改前已自动快照，可撤销/回退；AI 编辑在任务授权范围内。
        confirmed: true,
      );
      // 结构变了，仓库地图缓存立刻失效，后续 Agent 看到的是新文件。
      RepoMapBuilder.invalidate(workspace.project.rootPath);
      return <String, dynamic>{
        'path': r['path'],
        'written': r['written'],
        'diff_lines': (r['diff'] as List<dynamic>?)?.length ?? 0,
      };
    },
  );

  registry.registerLocal(
    name: 'fs.delete',
    description: '删除项目内单个文件（需用户确认），path 必填。'
        '删除目录或不存在的文件会失败；只想清空内容用 fs.write 写空。',
    inputSchema: <String, dynamic>{
      'type': 'object',
      'properties': <String, dynamic>{
        'path': <String, dynamic>{'type': 'string'},
      },
      'required': <String>['path'],
    },
    handler: (Map<String, dynamic> args, {CancelToken? cancel}) async {
      require(Permission.write);
      final String path = _requireString(args, 'path');
      // workspace.requestConfirm 为 null 时 deleteFile 会拒绝删除。
      final Future<Map<String, dynamic>> out = workspace.deleteFile(path);
      RepoMapBuilder.invalidate(workspace.project.rootPath);
      return out;
    },
  );

  registry.registerLocal(
    name: 'terminal.run',
    description: '执行一条 shell 命令，返回 stdout/stderr 与退出码。构建、跑测试、装工具、跑脚本都走这里。'
        '非 0 退出码就是失败，读 stderr 再决定下一步，不要原样重试。'
        '读写搜文件优先用 fs.* 工具，别拼 cat/sed/grep。'
        '默认在项目根执行；working_directory 可传项目内相对路径，也可传绝对路径（如 /tmp、数据目录）。'
        '环境缺命令时结果里会带 hint（替代做法与安装命令），按 hint 换法子，别反复重试同一条命令。',
    inputSchema: <String, dynamic>{
      'type': 'object',
      'properties': <String, dynamic>{
        'command': <String, dynamic>{'type': 'string', 'description': '要执行的命令'},
        'working_directory': <String, dynamic>{
          'type': 'string',
          'description': '相对项目根的工作目录，默认项目根目录',
        },
        'timeout_seconds': <String, dynamic>{
          'type': 'integer',
          'description': '超时时间（秒），默认 120（下载/构建可调大），最大 600',
        },
      },
      'required': <String>['command'],
    },
    handler: (Map<String, dynamic> args, {CancelToken? cancel}) async {
      require(Permission.terminal);
      final String command = _requireString(args, 'command');
      final String relDir = (args['working_directory'] as String?) ?? '';
      // 绝对路径直接放行：装工具/下载/临时目录都可能在项目外。
      final bool absolute = relDir.startsWith('/') ||
          RegExp(r'^[A-Za-z]:[\\/]').hasMatch(relDir);
      final String cwd = relDir.isEmpty
          ? workspace.repo.resolve(workspace.project.rootPath)
          : absolute
              ? relDir
              : workspace.repo.resolve(relDir);
      final int timeoutSec =
          ((args['timeout_seconds'] as num?)?.toInt() ?? 120).clamp(1, 600);
      if (confirmTerminal != null) {
        final bool ok =
            await confirmTerminal(command, 'agent terminal command');
        if (!ok) throw StateError('terminal command not confirmed');
      }
      return runShellCommand(
        command,
        workingDirectory: cwd,
        timeout: Duration(seconds: timeoutSec),
        cancel: cancel,
      );
    },
  );

  // 截图：Agent 能把看到的画面直接交给用户（浏览器由系统环境提供）。
  registerMediaTools(registry, workspace: workspace, policy: policy);
}

/// 在指定目录执行 shell 命令，统一返回 stdout/stderr/exit_code（支持超时与取消）。
Future<Map<String, dynamic>> runShellCommand(
  String command, {
  String? workingDirectory,
  Duration timeout = const Duration(seconds: 60),
  CancelToken? cancel,
}) async {
  cancel?.throwIfCancelled();
  final List<String> parts = ShellCommand.forCommand(command);
  final Stopwatch sw = Stopwatch()..start();
  Process? proc;
  try {
    proc = await Process.start(
      parts.first,
      parts.skip(1).toList(),
      workingDirectory: workingDirectory,
      // 额外 PATH（数据目录 bin、用户配置的目录）优先于系统 PATH。
      environment: Toolchain.active.environment,
      includeParentEnvironment: true,
    );
    final StringBuffer outBuf = StringBuffer();
    final StringBuffer errBuf = StringBuffer();
    final Future<void> outDone = proc.stdout
        .transform(const Utf8Decoder(allowMalformed: true))
        .listen((String s) {
      if (outBuf.length < _maxOutputChars) outBuf.write(s);
    }).asFuture<void>();
    final Future<void> errDone = proc.stderr
        .transform(const Utf8Decoder(allowMalformed: true))
        .listen((String s) {
      if (errBuf.length < _maxOutputChars) errBuf.write(s);
    }).asFuture<void>();

    bool timedOut = false;
    bool cancelled = false;
    void killProc() {
      try {
        proc?.kill();
      } catch (_) {}
    }

    cancel?.onCancel(() {
      cancelled = true;
      killProc();
    });
    int exitCode;
    try {
      exitCode = await proc.exitCode.timeout(timeout);
    } on TimeoutException {
      timedOut = true;
      killProc();
      exitCode = await proc.exitCode
          .timeout(const Duration(seconds: 2), onTimeout: () => -1);
    }
    await Future.wait<void>(<Future<void>>[outDone, errDone])
        .timeout(const Duration(seconds: 2), onTimeout: () => <void>[]);
    sw.stop();
    final String stdout = outBuf.toString();
    final String stderr = errBuf.toString();
    // 命令不存在时直接给出「缺什么 / 怎么绕 / 怎么装」，避免模型反复重试。
    final String hint =
        Toolchain.active.hintFor(command, cancelled ? -1 : exitCode, stderr);
    return <String, dynamic>{
      'command': command,
      'stdout': stdout.length > _maxOutputChars
          ? '${stdout.substring(0, _maxOutputChars)}…（已截断）'
          : stdout,
      'stderr': stderr.length > _maxOutputChars
          ? '${stderr.substring(0, _maxOutputChars)}…（已截断）'
          : stderr,
      'exit_code': cancelled ? -1 : exitCode,
      'timed_out': timedOut,
      'cancelled': cancelled,
      'elapsed_ms': sw.elapsedMilliseconds,
      if (hint.isNotEmpty) 'hint': hint,
    };
  } catch (e) {
    try {
      proc?.kill();
    } catch (_) {}
    return <String, dynamic>{
      'command': command,
      'stdout': '',
      'stderr': e.toString(),
      'exit_code': -1,
      'timed_out': false,
      'cancelled': cancel?.isCancelled ?? false,
      'elapsed_ms': sw.elapsedMilliseconds,
    };
  }
}

String _requireString(Map<String, dynamic> args, String key) {
  final Object? v = args[key];
  if (v == null || v.toString().trim().isEmpty) {
    final String got =
        args.keys.isEmpty ? '无参数' : '已收到 ${args.keys.join(', ')}';
    throw ArgumentError('缺少必填参数 "$key"（$got）。请带上 "$key" 重新调用本工具，'
        '参数必须是对象，不要只给 content。');
  }
  return v.toString().trim();
}
