/// 平台适配层：隔离 Windows / Linux 差异，UI 不直接堆叠平台逻辑。

import 'dart:io';

import 'package:forgeai_core/forgeai_core.dart';

class DesktopAdapter {
  bool get isWindows => Platform.isWindows;
  bool get isLinux => Platform.isLinux;

  String get platformName {
    if (isWindows) return 'Windows';
    if (isLinux) return 'Linux';
    return Platform.operatingSystem;
  }

  /// 默认项目目录（应用私有目录下）。
  String defaultProjectRoot() {
    final String base = Platform.isWindows
        ? (Platform.environment['APPDATA'] ??
            Platform.environment['USERPROFILE'] ??
            '.')
        : (Platform.environment['HOME'] ?? '.');
    return '$base${Platform.pathSeparator}ForgeAI';
  }

  /// 构造系统 shell 命令。
  List<String> shellCommand(String command) => ShellCommand.forCommand(command);

  /// 是否支持无头网页模式（Linux 支持）。
  bool get supportsHeadless => isLinux;
}
