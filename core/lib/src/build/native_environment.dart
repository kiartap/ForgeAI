/// 原生编译模式。
///
/// 优先使用系统已安装的编译器/SDK/包管理器/运行时；显示工具路径与版本，避免误用。
/// 缺少工具时给出安装计划（经用户确认后执行），提供一键安装脚本。

import 'dart:async';
import 'dart:io';

import '../terminal/terminal_shell.dart';
import 'build_environment.dart';
import 'build_result.dart';

class ToolInfo {
  final String name;
  final String path;
  final String version;
  const ToolInfo(this.name, this.path, this.version);

  Map<String, dynamic> toJson() => <String, dynamic>{
        'name': name,
        'path': path,
        'version': version,
      };
}

class NativeEnvironment implements BuildEnvironment {
  final bool Function(String command, String reason)? confirmInstall;
  ProcessTerminalShell? _shell;

  NativeEnvironment({this.confirmInstall});

  @override
  String get mode => 'native';

  /// 探测工具路径与版本（which/where + --version）。
  Future<ToolInfo?> detectTool(String name, {String versionFlag = '--version'}) async {
    final String which = Platform.isWindows ? 'where' : 'which';
    try {
      final ProcessResult loc = await Process.run(which, <String>[name]);
      if (loc.exitCode != 0) return null;
      final String path = loc.stdout.toString().split('\n').first.trim();
      if (path.isEmpty) return null;
      String version = '';
      try {
        final ProcessResult v = await Process.run(path, <String>[versionFlag])
            .timeout(const Duration(seconds: 10));
        version = (v.stdout.toString() + v.stderr.toString())
            .split('\n')
            .first
            .trim();
      } catch (_) {
        version = '(版本探测失败)';
      }
      return ToolInfo(name, path, version);
    } catch (_) {
      return null;
    }
  }

  @override
  Future<Map<String, dynamic>> describe() async {
    final List<String> tools = <String>['dart', 'flutter', 'git', 'docker'];
    final Map<String, dynamic> result = <String, dynamic>{};
    for (final String t in tools) {
      final ToolInfo? info = await detectTool(t);
      result[t] = info?.toJson();
    }
    return result;
  }

  /// 生成安装计划（不静默执行）。每项含命令与需要的权限说明。
  List<Map<String, dynamic>> installPlan(Iterable<String> missingTools) {
    return missingTools.map((String tool) {
      final String cmd = Platform.isWindows
          ? 'winget install --id ${_wingetId(tool)}'
          : 'sudo apt-get install -y ${_aptName(tool)}';
      return <String, dynamic>{
        'tool': tool,
        'command': cmd,
        'privilege': Platform.isWindows ? '需要管理员权限' : '需要 sudo 权限',
        'description': '安装 $tool 及其依赖',
      };
    }).toList();
  }

  String _aptName(String tool) {
    switch (tool) {
      case 'git':
        return 'git';
      case 'docker':
        return 'docker.io';
      default:
        return tool;
    }
  }

  String _wingetId(String tool) {
    switch (tool) {
      case 'git':
        return 'Git.Git';
      case 'docker':
        return 'Docker.DockerDesktop';
      case 'dart':
        return 'Google.DartSDK';
      case 'flutter':
        return 'Google.Flutter';
      default:
        return tool;
    }
  }

  /// 经用户确认后执行单条安装命令。
  Future<ProcessResult> executeInstall(String command, String reason) async {
    final bool ok = confirmInstall?.call(command, reason) ?? false;
    if (!ok) throw StateError('用户未确认安装: $command');
    final List<String> parts = ShellCommand.forCommand(command);
    return Process.run(parts.first, parts.skip(1).toList(), runInShell: true);
  }

  @override
  Future<BuildResult> run(String command, {String? workingDirectory}) async {
    final Stopwatch sw = Stopwatch()..start();
    _shell = ProcessTerminalShell();
    final List<String> parts = ShellCommand.forCommand(command);
    await _shell!.start(parts.first,
        args: parts.skip(1).toList(), workingDirectory: workingDirectory);
    final TerminalResult result = await _shell!.wait();
    sw.stop();
    return BuildResult.fromTerminal(result,
        mode: mode, elapsed: sw.elapsed);
  }

  @override
  Future<void> stop() async {
    await _shell?.kill();
  }
}
