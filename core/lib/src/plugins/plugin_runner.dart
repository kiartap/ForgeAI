/// 插件真实加载器。
///
/// 通过 `dart run <entry>` 子进程启动 Dart 原生插件入口，读取其 stdout 首行
/// descriptor（JSON），校验 id/api_version 后驱动生命周期。插件崩溃只标记该插件，
/// 不影响宿主与其它插件。通信遵循 JSON-RPC 2.0（宿主侧能力经 PluginBridge 暴露）。

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../security/permission_policy.dart';
import '../tools/logger.dart';
import 'plugin.dart';

class PluginLoadResult {
  final bool ok;
  final String phase;
  final Map<String, dynamic>? descriptor;
  final String? error;
  const PluginLoadResult({
    required this.ok,
    required this.phase,
    this.descriptor,
    this.error,
  });

  Map<String, dynamic> toJson() => <String, dynamic>{
        'ok': ok,
        'phase': phase,
        if (descriptor != null) 'descriptor': descriptor,
        if (error != null) 'error': error,
      };
}

class PluginRunner {
  final PluginManager manager;
  final Logger logger;

  /// 允许的插件根目录（entry 必须位于此目录内，防止任意路径执行）。
  final String? pluginRoot;

  PluginRunner({required this.manager, required this.logger, this.pluginRoot});

  /// 校验 entry 路径是否在允许范围内。
  bool _entryAllowed(String entry) {
    if (pluginRoot == null) return true;
    final Uri rootUri = Uri.directory(pluginRoot!);
    final Uri entryUri = Uri.file(entry);
    final String root = rootUri.normalizePath().path;
    final String file = entryUri.normalizePath().path;
    return file == root || file.startsWith('${root.endsWith('/') ? root : '$root/'}');
  }

  /// 启动插件：运行 entry，读取首行 descriptor，校验后置为 running。
  Future<PluginLoadResult> load(String pluginId, String entry,
      {Duration timeout = const Duration(seconds: 20)}) async {
    final PluginState? state = manager.get(pluginId);
    if (state == null) {
      return PluginLoadResult(ok: false, phase: 'unloaded', error: 'plugin not installed');
    }
    if (!_entryAllowed(entry)) {
      return PluginLoadResult(ok: false, phase: state.phase.name, error: 'entry 超出插件目录范围');
    }
    final File f = File(entry);
    if (!f.existsSync()) {
      return PluginLoadResult(ok: false, phase: state.phase.name, error: 'entry 不存在: $entry');
    }
    try {
      final Process p = await Process.start(
        'dart',
        <String>['run', entry],
        workingDirectory: pluginRoot,
      );
      final Completer<Map<String, dynamic>?> desc = Completer<Map<String, dynamic>?>();
      final StringBuffer err = StringBuffer();
      p.stdout
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .listen((String line) {
        if (!desc.isCompleted && line.trim().isNotEmpty) {
          try {
            desc.complete(jsonDecode(line.trim()) as Map<String, dynamic>);
          } catch (_) {
            desc.complete(null);
          }
        }
      });
      p.stderr.transform(utf8.decoder).listen((String s) => err.write(s));

      Map<String, dynamic>? descriptor;
      try {
        descriptor = await desc.future.timeout(timeout);
      } on TimeoutException {
        p.kill(ProcessSignal.sigkill);
        manager.markCrashed(pluginId, '启动超时');
        return PluginLoadResult(ok: false, phase: 'crashed', error: '插件启动超时');
      }

      if (descriptor == null) {
        p.kill(ProcessSignal.sigkill);
        manager.markCrashed(pluginId, 'descriptor 无效');
        return PluginLoadResult(ok: false, phase: 'crashed', error: '插件 descriptor 不是有效 JSON');
      }

      final String declaredId = (descriptor['plugin'] as String?) ?? '';
      final int api = (descriptor['api_version'] as num?)?.toInt() ?? -1;
      if (declaredId.isNotEmpty && declaredId != state.manifest.id) {
        p.kill(ProcessSignal.sigkill);
        manager.markCrashed(pluginId, 'id 不匹配: $declaredId');
        return PluginLoadResult(ok: false, phase: 'crashed', error: '插件 id 与 manifest 不一致');
      }
      if (api != state.manifest.apiVersion) {
        p.kill(ProcessSignal.sigkill);
        manager.markCrashed(pluginId, 'api_version 不匹配');
        return PluginLoadResult(ok: false, phase: 'crashed', error: 'api_version 与 manifest 不一致');
      }

      // 授权 → 初始化 → 运行（仅授予 manifest 声明且在宿主侧已放行的权限）。
      manager.authorize(pluginId, state.manifest.permissions.map((Permission p) => p.wireName));
      manager.initialize(pluginId);
      manager.start(pluginId);

      // 插件为短生命周期示例：记录 descriptor 后结束进程；长时间运行插件会常驻。
      final int exit = await p.exitCode.timeout(timeout, onTimeout: () {
        p.kill(ProcessSignal.sigkill);
        return 0;
      });
      if (exit != 0 && err.isNotEmpty) {
        manager.markCrashed(pluginId, err.toString().trim());
        return PluginLoadResult(ok: false, phase: 'crashed', error: '插件退出码 $exit');
      }
      logger.info('plugin:$pluginId', 'loaded ${state.manifest.name} (exit=$exit)');
      return PluginLoadResult(
        ok: true,
        phase: manager.get(pluginId)!.phase.name,
        descriptor: descriptor,
      );
    } on ProcessException catch (e) {
      manager.markCrashed(pluginId, e.message);
      return PluginLoadResult(ok: false, phase: 'crashed', error: '无法启动 dart: ${e.message}');
    } catch (e) {
      manager.markCrashed(pluginId, e.toString());
      return PluginLoadResult(ok: false, phase: 'crashed', error: Logger.redact(e.toString()));
    }
  }
}
