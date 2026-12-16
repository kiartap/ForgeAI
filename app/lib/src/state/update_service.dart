import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// 桌面端版本检查与一键更新。
///
/// 更新源：GitHub Releases（或 FORGEAI_ASSET_BASE 覆盖，便于内网/测试）。
/// 流程：查询最新 tag → 下载对应平台包 → 解压到暂存目录 →
/// 启动独立脚本，等待当前进程退出后替换程序目录并重启（用户数据在
/// ~/ForgeAI 下，不随程序目录替换，更新不丢数据）。
class UpdateService {
  /// 构建时由 CI 通过 --dart-define=FORGEAI_VERSION 注入；本地开发回退到 0.3.0。
  static const String _compiledVersion =
      String.fromEnvironment('FORGEAI_VERSION', defaultValue: '0.3.0');
  static String get currentVersion => _compiledVersion;

  /// 设置 FORGEAI_DISABLE_UPDATE_CHECK=1 可关闭启动时自动检查更新。
  static bool get startupCheckDisabled =>
      Platform.environment['FORGEAI_DISABLE_UPDATE_CHECK'] == '1';

  static String get assetName => Platform.isWindows
      ? 'forgeai-windows-x64.zip'
      : 'forgeai-linux-x64.tar.gz';

  /// 语义化版本比较：a > b 返回 1，相等 0，小于 -1。
  static int compareVersions(String a, String b) {
    List<int> parse(String v) {
      final String cleaned =
          v.replaceFirst(RegExp(r'^[vV]'), '').split('-').first;
      return cleaned
          .split('.')
          .map((String e) => int.tryParse(e) ?? 0)
          .toList();
    }

    final List<int> pa = parse(a);
    final List<int> pb = parse(b);
    final int n = pa.length > pb.length ? pa.length : pb.length;
    for (int i = 0; i < n; i++) {
      final int x = i < pa.length ? pa[i] : 0;
      final int y = i < pb.length ? pb[i] : 0;
      if (x != y) return x > y ? 1 : -1;
    }
    return 0;
  }

  /// 返回最新 release tag（形如 v0.2.0）。失败抛出异常。
  static Future<String> checkLatest() async {
    final String? overrideTag = Platform.environment['FORGEAI_RELEASE_TAG'];
    if (overrideTag != null && overrideTag.isNotEmpty) return overrideTag;
    final HttpClient http = HttpClient()
      ..connectionTimeout = const Duration(seconds: 10);
    try {
      final HttpClientRequest req = await http.getUrl(
          Uri.parse('https://github.com/kiartap/ForgeAI/releases/latest'));
      req.followRedirects = false;
      final HttpClientResponse resp = await req.close();
      await resp.drain<void>();
      final String? location = resp.headers.value('location');
      if (location != null && location.isNotEmpty) {
        final String seg =
            location.split('/').where((String s) => s.isNotEmpty).last;
        if (seg.isNotEmpty) return seg;
      }
      if (resp.statusCode == 200) return currentVersion;
      throw UpdateException('检查更新失败（HTTP ${resp.statusCode}）');
    } on UpdateException {
      rethrow;
    } catch (e) {
      throw UpdateException('无法连接更新服务器：$e');
    } finally {
      http.close(force: true);
    }
  }

  static Directory _updateRoot() {
    final String home = Platform.environment['HOME'] ??
        Platform.environment['USERPROFILE'] ??
        '.';
    final String sep = Platform.pathSeparator;
    return Directory('$home${sep}ForgeAI${sep}updates');
  }

  static String _assetUrl(String tag) {
    final String? base = Platform.environment['FORGEAI_ASSET_BASE'];
    if (base != null && base.isNotEmpty) {
      final String b =
          base.endsWith('/') ? base.substring(0, base.length - 1) : base;
      return '$b/$assetName';
    }
    return 'https://github.com/kiartap/ForgeAI/releases/download/$tag/$assetName';
  }

  /// 下载并暂存新版本，返回已解压的暂存目录。
  static Future<Directory> downloadAndStage(
    String tag, {
    void Function(int received, int total)? onProgress,
  }) async {
    final Directory root = _updateRoot();
    final Directory stage = Directory(
        '${root.path}${Platform.pathSeparator}$tag${Platform.pathSeparator}stage');
    if (stage.existsSync()) stage.deleteSync(recursive: true);
    stage.createSync(recursive: true);
    final String sep = Platform.pathSeparator;
    final File archive = File('${root.path}${sep}$tag${sep}$assetName');
    if (!archive.parent.existsSync())
      archive.parent.createSync(recursive: true);

    final HttpClient http = HttpClient()
      ..connectionTimeout = const Duration(seconds: 15);
    int lastReported = -1;
    try {
      HttpClientRequest req = await http.getUrl(Uri.parse(_assetUrl(tag)));
      req.followRedirects = true;
      req.maxRedirects = 5;
      final HttpClientResponse resp = await req.close();
      if (resp.statusCode != 200) {
        throw UpdateException('下载失败（HTTP ${resp.statusCode}）');
      }
      final int total = resp.contentLength;
      final IOSink sink = archive.openWrite();
      int received = 0;
      await for (final List<int> chunk in resp) {
        sink.add(chunk);
        received += chunk.length;
        if (onProgress != null &&
            (received - lastReported > 65536 || received == total)) {
          lastReported = received;
          onProgress(received, total);
        }
      }
      await sink.flush();
      await sink.close();
    } on UpdateException {
      rethrow;
    } catch (e) {
      throw UpdateException('下载失败：$e');
    } finally {
      http.close(force: true);
    }

    // 解压到暂存目录。
    ProcessResult pr;
    if (Platform.isWindows) {
      final String ps = 'Expand-Archive -LiteralPath \'${archive.path}\' '
          '-DestinationPath \'${stage.path}\' -Force';
      pr = await Process.run(
          'powershell', <String>['-NoProfile', '-Command', ps]);
    } else {
      pr = await Process.run(
          'tar', <String>['-xzf', archive.path, '-C', stage.path]);
    }
    if (pr.exitCode != 0) {
      throw UpdateException('解压失败：${pr.stderr}');
    }
    // 某些包会多套一层目录：把唯一的顶层目录内容上提。
    final List<FileSystemEntity> top = stage.listSync();
    if (top.length == 1 && top.first is Directory) {
      final Directory inner = top.first as Directory;
      for (final FileSystemEntity e in inner.listSync()) {
        final String name = e.path.split(RegExp(r'[\\/]')).last;
        e.renameSync('${stage.path}$sep$name');
      }
      inner.deleteSync(recursive: true);
    }
    return stage;
  }

  /// 生成并启动独立更新脚本：等待当前进程退出 → 覆盖程序目录 → 重启。
  static Future<void> applyAndRestart(Directory stage) async {
    final String exe = Platform.resolvedExecutable;
    final String installDir = File(exe).parent.path;
    final String sep = Platform.pathSeparator;
    final String scriptPath =
        '${_updateRoot().path}${sep}apply_update${Platform.isWindows ? '.ps1' : '.sh'}';
    if (Platform.isWindows) {
      final String ps = r'''
param([int]$OldPid, [string]$Stage, [string]$Target, [string]$Exe)
try { Wait-Process -Id $OldPid -Timeout 60 -ErrorAction SilentlyContinue } catch { Start-Sleep -Seconds 2 }
for ($i = 0; $i -lt 20; $i++) {
  try {
    Copy-Item -Path (Join-Path $Stage '*') -Destination $Target -Recurse -Force -ErrorAction Stop
    break
  } catch { Start-Sleep -Milliseconds 500 }
}
Start-Process -FilePath $Exe
''';
      final File script = File(scriptPath)..writeAsStringSync(ps);
      await Process.start(
          'powershell',
          <String>[
            '-NoProfile',
            '-ExecutionPolicy',
            'Bypass',
            '-File',
            script.path,
            '-OldPid',
            '$pid',
            '-Stage',
            stage.path,
            '-Target',
            installDir,
            '-Exe',
            exe,
          ],
          mode: ProcessStartMode.detached);
    } else {
      final String sh = '''
#!/bin/sh
# ForgeAI 一键更新：等待旧进程退出后替换程序目录并重启。
pid=$pid
stage="${_shQuote(stage.path)}"
target="${_shQuote(installDir)}"
exe="${_shQuote(exe)}"
i=0
while kill -0 "\$pid" 2>/dev/null && [ \$i -lt 120 ]; do sleep 0.5; i=\$((i+1)); done
for n in 1 2 3 4 5 6 7 8 9 10; do
  if cp -a "\$stage"/. "\$target"/ 2>/dev/null; then break; fi
  sleep 0.5
done
chmod +x "\$exe" 2>/dev/null
nohup "\$exe" >/dev/null 2>&1 &
exit 0
''';
      final File script = File(scriptPath)..writeAsStringSync(sh);
      await Process.start('/bin/sh', <String>[script.path],
          mode: ProcessStartMode.detached);
    }
  }

  static String _shQuote(String s) => "'${s.replaceAll("'", "'\\''")}'";

  /// 更新结果日志（测试/诊断用）。
  static Map<String, dynamic>? readEnvInfo() {
    return <String, dynamic>{
      'current': currentVersion,
      'asset': assetName,
      'tag_override': Platform.environment['FORGEAI_RELEASE_TAG'],
      'asset_base_override': Platform.environment['FORGEAI_ASSET_BASE'],
    };
  }

  static String prettyBytes(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    return '${(bytes / 1024 / 1024).toStringAsFixed(1)} MB';
  }

  static String encodeInfo(Map<String, dynamic> m) => jsonEncode(m);
}

class UpdateException implements Exception {
  final String message;
  UpdateException(this.message);
  @override
  String toString() => message;
}
