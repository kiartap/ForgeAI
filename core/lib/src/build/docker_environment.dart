/// Docker 编译模式。
///
/// 在容器中安装依赖、编译、运行和测试；容器与宿主隔离，限制项目访问范围。
/// 提供容器创建/启动/停止/重建/日志/资源限制；检测 Docker 是否安装、服务是否运行。

import 'dart:async';
import 'dart:io';

import '../terminal/terminal_shell.dart';
import 'build_environment.dart';
import 'build_result.dart';

class DockerUnavailableException implements Exception {
  final String message;
  DockerUnavailableException(this.message);
  @override
  String toString() => message;
}

class DockerEnvironment implements BuildEnvironment {
  final String image;
  final String containerName;
  final String projectMount; // 宿主项目路径
  final String containerWorkdir;
  final int memoryMb;
  final double cpus;

  ProcessTerminalShell? _shell;

  DockerEnvironment({
    required this.image,
    required this.containerName,
    required this.projectMount,
    this.containerWorkdir = '/workspace',
    this.memoryMb = 2048,
    this.cpus = 1.0,
  });

  @override
  String get mode => 'docker';

  @override
  Future<Map<String, dynamic>> describe() async {
    final bool installed = await isInstalled();
    bool running = false;
    if (installed) running = await isDaemonRunning();
    return <String, dynamic>{
      'docker_installed': installed,
      'daemon_running': running,
      'image': image,
      'container': containerName,
      'memory_mb': memoryMb,
      'cpus': cpus,
    };
  }

  Future<bool> isInstalled() async {
    try {
      final ProcessResult r =
          await Process.run('docker', <String>['--version']);
      return r.exitCode == 0;
    } catch (_) {
      return false;
    }
  }

  Future<bool> isDaemonRunning() async {
    try {
      final ProcessResult r = await Process.run('docker', <String>['info'])
          .timeout(const Duration(seconds: 15));
      return r.exitCode == 0;
    } on TimeoutException {
      return false;
    } catch (_) {
      return false;
    }
  }

  void _requireDocker() {
    // 同步检测由调用方先执行 describe()；此处仅构造命令。
  }

  /// 创建容器（若不存在）。挂载项目目录，限制内存与 CPU。
  Future<ProcessResult> createContainer() {
    _requireDocker();
    return Process.run('docker', <String>[
      'create',
      '--name',
      containerName,
      '--memory',
      '${memoryMb}m',
      '--cpus',
      cpus.toString(),
      '-v',
      '$projectMount:$containerWorkdir',
      '-w',
      containerWorkdir,
      image,
      'sleep',
      'infinity',
    ]);
  }

  Future<ProcessResult> startContainer() =>
      Process.run('docker', <String>['start', containerName]);

  Future<ProcessResult> stopContainer() =>
      Process.run('docker', <String>['stop', containerName]);

  Future<ProcessResult> removeContainer() =>
      Process.run('docker', <String>['rm', '-f', containerName]);

  Future<ProcessResult> rebuild() async {
    await removeContainer();
    await Process.run('docker', <String>['pull', image]);
    return createContainer();
  }

  Future<String> logs({int tail = 200}) async {
    final ProcessResult r = await Process.run(
        'docker', <String>['logs', '--tail', tail.toString(), containerName]);
    return r.stdout.toString();
  }

  @override
  Future<BuildResult> run(String command, {String? workingDirectory}) async {
    final Map<String, dynamic> info = await describe();
    if (info['docker_installed'] != true) {
      return BuildResult.error('未检测到 Docker，请先安装', mode: mode);
    }
    if (info['daemon_running'] != true) {
      return BuildResult.error('Docker 服务未运行，请启动 Docker daemon', mode: mode);
    }
    final ProcessResult created = await createContainer();
    if (created.exitCode != 0 &&
        !created.stderr.toString().contains('already in use')) {
      return BuildResult.error('容器创建失败: ${created.stderr}', mode: mode);
    }
    await startContainer();

    final Stopwatch sw = Stopwatch()..start();
    _shell = ProcessTerminalShell();
    final List<String> dockerArgs = <String>[
      'exec',
      '-i',
      containerName,
      'bash',
      '-lc',
      command
    ];
    await _shell!
        .start('docker', args: dockerArgs, workingDirectory: workingDirectory);
    final TerminalResult result = await _shell!.wait();
    sw.stop();
    return BuildResult.fromTerminal(result, mode: mode, elapsed: sw.elapsed);
  }

  @override
  Future<void> stop() async {
    await _shell?.kill();
    await stopContainer();
  }
}
