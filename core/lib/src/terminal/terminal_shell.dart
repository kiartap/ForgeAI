/// 终端抽象层。上层统一调用 start/write/resize/onOutput/kill。
/// Windows 接 PowerShell/cmd，Linux 接 bash；无头模式同样复用此接口。

import 'dart:async';
import 'dart:convert';
import 'dart:io';

class TerminalResult {
  final String stdout;
  final String stderr;
  final int exitCode;
  final bool stopped;
  const TerminalResult({
    required this.stdout,
    required this.stderr,
    required this.exitCode,
    this.stopped = false,
  });

  Map<String, dynamic> toJson() => <String, dynamic>{
        'stdout': stdout,
        'stderr': stderr,
        'exit_code': exitCode,
        'stopped': stopped,
      };
}

abstract class TerminalShell {
  Stream<String> get onOutput;
  Future<void> start(String command,
      {String? workingDirectory, List<String>? args});
  Future<void> write(String input);
  void resize(int rows, int cols);
  Future<void> kill();
}

/// 基于 Process 的实现（Windows/Linux 系统 shell）。
class ProcessTerminalShell implements TerminalShell {
  Process? _process;
  final StreamController<String> _output = StreamController<String>.broadcast();
  final StringBuffer _stdout = StringBuffer();
  final StringBuffer _stderr = StringBuffer();
  bool _stopped = false;

  @override
  Stream<String> get onOutput => _output.stream;

  @override
  Future<void> start(String command,
      {String? workingDirectory, List<String>? args}) async {
    final List<String> parts = <String>[command, ...?args];
    _process = await Process.start(
      parts.first,
      parts.skip(1).toList(),
      workingDirectory: workingDirectory,
      runInShell: true,
    );
    _process!.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen((String line) {
      _stdout.writeln(line);
      _output.add(line);
    });
    _process!.stderr
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen((String line) {
      _stderr.writeln(line);
      _output.add('[stderr] $line');
    });
    _process!.exitCode.then((int code) {
      _output.add('[exit:$code]');
    });
  }

  @override
  Future<void> write(String input) async {
    _process?.stdin.write('$input\n');
  }

  @override
  void resize(int rows, int cols) {
    // Process 无 PTY，resize 为 no-op；保留接口供 PTY 实现覆盖。
  }

  @override
  Future<void> kill() async {
    if (_process != null && !_stopped) {
      _stopped = true;
      _process!.kill();
    }
  }

  /// 等待命令结束并返回统一结果。
  Future<TerminalResult> wait() async {
    final int code = await _process!.exitCode;
    return TerminalResult(
      stdout: _stdout.toString(),
      stderr: _stderr.toString(),
      exitCode: _stopped ? -1 : code,
      stopped: _stopped,
    );
  }

  Future<void> close() => _output.close();
}

/// 系统 shell 命令构造（平台适配，不在 UI 堆叠平台逻辑）。
class ShellCommand {
  static List<String> forCommand(String command) {
    if (Platform.isWindows) {
      return <String>['cmd', '/c', command];
    }
    return <String>['bash', '-lc', command];
  }
}
