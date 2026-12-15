/// 编译运行环境抽象。

import 'build_result.dart';

abstract class BuildEnvironment {
  String get mode;

  /// 执行构建命令，返回统一结果。允许随时停止（通过返回的句柄）。
  Future<BuildResult> run(String command, {String? workingDirectory});

  /// 停止正在运行的任务。
  Future<void> stop();

  /// 环境探测信息（工具路径/版本/CPU/内存限制等）。
  Future<Map<String, dynamic>> describe();
}
