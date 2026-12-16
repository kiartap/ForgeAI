/// 两种编译模式统一返回结果。

import '../terminal/terminal_shell.dart';

enum BuildStatus { pending, running, success, failed, stopped }

class BuildResult {
  final String stdout;
  final String stderr;
  final int exitCode;
  final BuildStatus status;
  final Duration elapsed;
  final String mode; // 'docker' | 'native'

  const BuildResult({
    required this.stdout,
    required this.stderr,
    required this.exitCode,
    required this.status,
    required this.elapsed,
    required this.mode,
  });

  factory BuildResult.fromTerminal(
    TerminalResult r, {
    required String mode,
    required Duration elapsed,
  }) {
    final BuildStatus status = r.stopped
        ? BuildStatus.stopped
        : (r.exitCode == 0 ? BuildStatus.success : BuildStatus.failed);
    return BuildResult(
      stdout: r.stdout,
      stderr: r.stderr,
      exitCode: r.exitCode,
      status: status,
      elapsed: elapsed,
      mode: mode,
    );
  }

  factory BuildResult.error(String message, {required String mode}) =>
      BuildResult(
        stdout: '',
        stderr: message,
        exitCode: -1,
        status: BuildStatus.failed,
        elapsed: Duration.zero,
        mode: mode,
      );

  Map<String, dynamic> toJson() => <String, dynamic>{
        'stdout': stdout,
        'stderr': stderr,
        'exit_code': exitCode,
        'status': status.name,
        'elapsed_ms': elapsed.inMilliseconds,
        'mode': mode,
      };
}
