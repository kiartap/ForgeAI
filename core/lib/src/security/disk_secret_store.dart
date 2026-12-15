/// 磁盘密钥存储：把加密后的密钥持久化到本地数据目录。
///
/// 安全约束：
///  - 仅写入加密后的密文，绝不写明文；
///  - 文件权限 600（仅当前用户可读写）；
///  - 可配置数据目录，默认 ./forgeai_data（由宿主指定绝对路径更安全）。
/// 生产环境仍建议替换为系统密钥链。

import 'dart:io';

import 'secret_store.dart';

/// 用外部 chmod 设置 600（dart:io 的 File 无 setPermissions）。
Future<void> _chmod600(File f) async {
  if (Platform.isWindows) return;
  try {
    await Process.run('chmod', <String>['600', f.path]);
  } catch (_) {}
}

class DiskSecretStore extends SecretStore {
  final Directory dataDir;

  DiskSecretStore({required String machineSeed, required this.dataDir})
      : super(machineSeed: machineSeed);

  File _file(String key) {
    // 把 key 中的路径分隔符替换为下划线，避免越出 dataDir。
    final String safe = key.replaceAll(RegExp(r'[\\/]'), '_');
    return File('${dataDir.path}${Platform.pathSeparator}$safe.secret');
  }

  @override
  Future<void> saveKey(String key, String encryptedValue) async {
    if (!dataDir.existsSync()) dataDir.createSync(recursive: true);
    final File f = _file(key);
    await f.writeAsString(encryptedValue);
    await _chmod600(f);
  }

  @override
  Future<String?> loadKey(String key) async {
    final File f = _file(key);
    if (!f.existsSync()) return null;
    return f.readAsString();
  }

  @override
  Future<void> deleteKey(String key) async {
    final File f = _file(key);
    if (f.existsSync()) await f.delete();
  }
}
