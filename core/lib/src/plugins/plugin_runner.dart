/// 插件真实加载器（常驻双向 JSON-RPC）。
///
/// 通过 `dart run <entry>` 启动 Dart 原生插件入口：
///  1. 读取首行 stdout descriptor（JSON），校验 plugin id / api_version；
///  2. 建立长效 stdio 通道：插件 stdout 的每一行是一条 JSON-RPC 请求/通知，
///     经 PluginBridge 调用宿主能力后，把响应写回插件 stdin；
///  3. 宿主也可通过 [PluginSession.call] 主动调用插件暴露的方法。
///
/// 安全：entry 必须在 pluginRoot 内；插件崩溃/超时/退出都被隔离，
/// 仅标记该插件状态，不影响宿主任务与其它插件。

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../rpc/json_rpc.dart';
import '../security/permission_policy.dart';
import '../tools/logger.dart';
import 'plugin.dart';
import 'plugin_bridge.dart';
import 'plugin_host.dart';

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

/// 插件主动通知的轻量结构（避免宿主与 SDK 相互依赖）。
class PluginNotificationLike {
  final String pluginId;
  final String method;
  final Object? params;

  const PluginNotificationLike({
    required this.pluginId,
    required this.method,
    this.params,
  });

  Map<String, dynamic> toJson() => <String, dynamic>{
        'plugin_id': pluginId,
        'method': method,
        'params': params,
      };
}

/// 一个运行中的插件会话：持有进程、专属桥与双向 RPC 泵。
class PluginSession {
  final String pluginId;
  final Process process;
  final PluginBridge bridge;
  final Logger logger;
  final PluginManager manager;
  final StreamSubscription<String> stdoutSub;

  final StringBuffer _stderr = StringBuffer();
  int _nextId = 0;
  final Map<Object, Completer<RpcMessage>> _pending =
      <Object, Completer<RpcMessage>>{};
  final StreamController<PluginNotificationLike> _notifications =
      StreamController<PluginNotificationLike>.broadcast();

  /// 最近通知缓存：新订阅者可回放，避免早期事件丢失。
  final List<PluginNotificationLike> _notificationLog =
      <PluginNotificationLike>[];

  bool _closed = false;

  PluginSession({
    required this.pluginId,
    required this.process,
    required this.bridge,
    required this.logger,
    required this.manager,
    required this.stdoutSub,
  }) {
    process.stderr
        .transform(utf8.decoder)
        .listen((String s) => _stderr.write(s));
    process.exitCode.then((int code) {
      _closed = true;
      for (final Completer<RpcMessage> c in _pending.values) {
        if (!c.isCompleted) {
          c.complete(
              RpcMessage.errorResponse(null, -32001, 'plugin exited ($code)'));
        }
      }
      _pending.clear();
    });
  }

  bool get isAlive => !_closed;
  String get stderr => _stderr.toString();

  /// 通知流；订阅时先回放已缓存的历史通知。
  Stream<PluginNotificationLike> get notifications async* {
    for (final PluginNotificationLike n
        in List<PluginNotificationLike>.from(_notificationLog)) {
      yield n;
    }
    yield* _notifications.stream;
  }

  List<PluginNotificationLike> get notificationLog =>
      List<PluginNotificationLike>.unmodifiable(_notificationLog);

  void _emitNotification(PluginNotificationLike n) {
    _notificationLog.add(n);
    if (_notificationLog.length > 200) _notificationLog.removeAt(0);
    if (!_notifications.isClosed) _notifications.add(n);
  }

  /// 处理插件 stdout 的一行（由 Runner 的单一订阅驱动）。
  void feed(String line) {
    final String text = line.trim();
    if (text.isEmpty) return;
    final RpcMessage msg = RpcMessage.parse(text);

    // 宿主主动调用的响应 → 归还等待方。
    if (msg.type == RpcMessageType.result || msg.type == RpcMessageType.error) {
      final Completer<RpcMessage>? c = _pending.remove(msg.id);
      if (c != null && !c.isCompleted) c.complete(msg);
      return;
    }

    // 插件通知（method 可为 log/done/任意自定义事件）。
    if (msg.isNotification) {
      _emitNotification(PluginNotificationLike(
        pluginId: pluginId,
        method: msg.method ?? 'notification',
        params: msg.params,
      ));
      // notify.emit 还需走桥触发宿主回调（onNotification）。
      bridge.handle(text);
      return;
    }

    // 插件请求 → 桥调用宿主能力 → 响应写回 stdin。
    if (msg.isRequest || msg.type == RpcMessageType.parseError) {
      bridge.handle(text).then((String? resp) {
        if (resp != null && !_closed) process.stdin.writeln(resp);
      }).catchError((Object e) {
        manager.markCrashed(pluginId, e.toString());
        logger.error('plugin:$pluginId',
            'rpc handler crashed: ${Logger.redact(e.toString())}');
      });
    }
  }

  /// 宿主主动调用插件方法。
  Future<RpcMessage> call(String method, [Object? params]) async {
    if (_closed) {
      return RpcMessage.errorResponse(null, -32001, 'plugin not running');
    }
    final int id = --_nextId; // 负数 id 与插件正整数 id 区分，避免冲突。
    final Completer<RpcMessage> completer = Completer<RpcMessage>();
    _pending[id] = completer;
    process.stdin
        .writeln(RpcMessage.request(id, method, params).toJsonString());
    try {
      return await completer.future.timeout(const Duration(seconds: 30));
    } on TimeoutException {
      _pending.remove(id);
      return RpcMessage.errorResponse(id, -32002, 'plugin call timeout');
    }
  }

  /// 结束会话。
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    await stdoutSub.cancel();
    try {
      process.stdin.close();
    } catch (_) {}
    process.kill();
    try {
      await process.exitCode.timeout(const Duration(seconds: 2));
    } on TimeoutException {
      process.kill(ProcessSignal.sigkill);
    }
    if (!_notifications.isClosed) await _notifications.close();
  }
}

class PluginRunner {
  final PluginManager manager;
  final Logger logger;

  /// 允许的插件根目录（entry 必须位于此目录内，防止任意路径执行）。
  final String? pluginRoot;

  /// 宿主能力中心：为每个插件创建已注册能力的桥。为 null 时桥无方法（测试隔离用）。
  final PluginHost? host;

  final Map<String, PluginSession> _sessions = <String, PluginSession>{};

  PluginRunner({
    required this.manager,
    required this.logger,
    this.pluginRoot,
    this.host,
  });

  PluginSession? session(String pluginId) => _sessions[pluginId];

  bool isRunning(String pluginId) => _sessions[pluginId]?.isAlive ?? false;

  /// 把 entry 规范为绝对路径：相对 entry 相对 pluginRoot 解析。
  String _resolveEntry(String entry) {
    if (pluginRoot != null && !_isAbsolutePath(entry)) {
      return _joinPath(pluginRoot!, entry);
    }
    return entry;
  }

  static bool _isAbsolutePath(String p) {
    if (p.startsWith('/') || p.startsWith('\\')) return true;
    return p.length >= 3 &&
        p.codeUnitAt(1) == 58 &&
        (p.codeUnitAt(2) == 47 || p.codeUnitAt(2) == 92); // C:\ 或 C:/
  }

  static String _joinPath(String base, String child) {
    final String b = base.replaceAll('\\', '/');
    final String c = child.replaceAll('\\', '/');
    return '${b.endsWith('/') ? b : '$b/'}${c.startsWith('/') ? c.substring(1) : c}';
  }

  /// 校验规范化后的 entry 绝对路径是否位于允许的 pluginRoot 内。
  bool _entryAllowed(String resolvedEntry) {
    if (pluginRoot == null) return true;
    final String root = pluginRoot!.replaceAll('\\', '/');
    final String file = resolvedEntry.replaceAll('\\', '/');
    final String normalizedRoot =
        root.endsWith('/') ? root.substring(0, root.length - 1) : root;
    return file == normalizedRoot || file.startsWith('$normalizedRoot/');
  }

  /// 启动插件：运行 entry，握手校验后进入常驻 RPC 模式。
  Future<PluginLoadResult> load(
    String pluginId,
    String entry, {
    Duration timeout = const Duration(seconds: 20),
  }) async {
    final PluginState? state = manager.get(pluginId);
    if (state == null) {
      return PluginLoadResult(
          ok: false, phase: 'unloaded', error: 'plugin not installed');
    }
    final String resolvedEntry = _resolveEntry(entry);
    if (!_entryAllowed(resolvedEntry)) {
      return PluginLoadResult(
          ok: false, phase: state.phase.name, error: 'entry 超出插件目录范围');
    }
    if (!File(resolvedEntry).existsSync()) {
      return PluginLoadResult(
          ok: false,
          phase: state.phase.name,
          error: 'entry 不存在: $resolvedEntry');
    }
    try {
      final Process p = await Process.start(
        'dart',
        <String>['run', resolvedEntry],
        workingDirectory: pluginRoot,
      );

      // 单一 stdout 订阅：首行走握手，之后每行交给 session.feed。
      final Completer<Map<String, dynamic>?> desc =
          Completer<Map<String, dynamic>?>();
      bool gotDescriptor = false;
      PluginSession? session;
      final StreamSubscription<String> stdoutSub = p.stdout
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .listen((String line) {
        if (!gotDescriptor) {
          if (line.trim().isEmpty) return;
          gotDescriptor = true;
          try {
            desc.complete(jsonDecode(line.trim()) as Map<String, dynamic>);
          } catch (_) {
            desc.complete(null);
          }
          return;
        }
        session?.feed(line);
      });

      Map<String, dynamic>? descriptor;
      try {
        descriptor = await desc.future.timeout(timeout);
      } on TimeoutException {
        p.kill(ProcessSignal.sigkill);
        manager.markCrashed(pluginId, '启动超时');
        await stdoutSub.cancel();
        return PluginLoadResult(ok: false, phase: 'crashed', error: '插件启动超时');
      }

      if (descriptor == null) {
        p.kill(ProcessSignal.sigkill);
        manager.markCrashed(pluginId, 'descriptor 无效');
        await stdoutSub.cancel();
        return PluginLoadResult(
            ok: false, phase: 'crashed', error: '插件 descriptor 不是有效 JSON');
      }

      final String declaredId = (descriptor['plugin'] as String?) ?? '';
      final int api = (descriptor['api_version'] as num?)?.toInt() ?? -1;
      if (declaredId.isNotEmpty && declaredId != state.manifest.id) {
        p.kill(ProcessSignal.sigkill);
        manager.markCrashed(pluginId, 'id 不匹配: $declaredId');
        await stdoutSub.cancel();
        return PluginLoadResult(
            ok: false, phase: 'crashed', error: '插件 id 与 manifest 不一致');
      }
      if (api != state.manifest.apiVersion) {
        p.kill(ProcessSignal.sigkill);
        manager.markCrashed(pluginId, 'api_version 不匹配');
        await stdoutSub.cancel();
        return PluginLoadResult(
            ok: false, phase: 'crashed', error: 'api_version 与 manifest 不一致');
      }

      manager.authorize(pluginId,
          state.manifest.permissions.map((Permission p) => p.wireName));
      manager.initialize(pluginId);
      manager.start(pluginId);

      final PluginBridge bridge = host != null
          ? host!.createBridge(pluginId)
          : PluginBridge(plugins: manager, pluginId: pluginId, logger: logger);
      session = PluginSession(
        pluginId: pluginId,
        process: p,
        bridge: bridge,
        logger: logger,
        manager: manager,
        stdoutSub: stdoutSub,
      );
      _sessions[pluginId] = session;

      logger.info('plugin:$pluginId',
          'loaded ${state.manifest.name}, rpc pump running');
      return PluginLoadResult(
        ok: true,
        phase: manager.get(pluginId)!.phase.name,
        descriptor: descriptor,
      );
    } on ProcessException catch (e) {
      manager.markCrashed(pluginId, e.message);
      return PluginLoadResult(
          ok: false, phase: 'crashed', error: '无法启动 dart: ${e.message}');
    } catch (e) {
      manager.markCrashed(pluginId, e.toString());
      return PluginLoadResult(
          ok: false, phase: 'crashed', error: Logger.redact(e.toString()));
    }
  }

  Future<RpcMessage> call(String pluginId, String method, [Object? params]) {
    final PluginSession? s = _sessions[pluginId];
    if (s == null || !s.isAlive) {
      return Future<RpcMessage>.value(
          RpcMessage.errorResponse(null, -32001, 'plugin not running'));
    }
    return s.call(method, params);
  }

  Future<PluginLoadResult> unload(String pluginId) async {
    final PluginSession? s = _sessions.remove(pluginId);
    if (s != null) await s.close();
    manager.unload(pluginId);
    return PluginLoadResult(
        ok: true, phase: manager.get(pluginId)?.phase.name ?? 'unloaded');
  }
}
