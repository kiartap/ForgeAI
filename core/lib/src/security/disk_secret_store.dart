/// 磁盘密钥存储：把加密后的密钥持久化到本地数据目录。
///
/// 安全约束：
///  - 仅写入加密后的密文（AEAD），绝不写明文；
///  - 文件权限 600（仅当前用户可读写）；
///  - 机器种子优先来自 FORGEAI_MACHINE_SEED 环境变量；未提供时在数据目录
///    生成随机种子文件（600 权限）并复用，绝不使用写死的默认种子；
///  - 生产环境仍建议替换为系统密钥链。

import 'dart:convert';
import 'dart:io';
import 'dart:math';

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

  DiskSecretStore({required super.machineSeed, required this.dataDir});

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

/// 读取或创建机器种子。
///
/// 优先级：显式传入的 [envSeed]（如 FORGEAI_MACHINE_SEED）> 数据目录下已有的
/// `machine.seed` > 新生成的 32 字节随机种子（写入文件并设 600 权限）。
Future<String> loadOrCreateMachineSeed(
  Directory dataDir, {
  String? envSeed,
}) async {
  if (envSeed != null && envSeed.isNotEmpty) return envSeed;
  if (!dataDir.existsSync()) dataDir.createSync(recursive: true);
  final File seedFile =
      File('${dataDir.path}${Platform.pathSeparator}machine.seed');
  if (seedFile.existsSync()) {
    final String existing = seedFile.readAsStringSync().trim();
    if (existing.isNotEmpty) return existing;
  }
  final Random rnd = Random.secure();
  final List<int> bytes = List<int>.generate(32, (_) => rnd.nextInt(256));
  final String seed = base64Url.encode(bytes).replaceAll('=', '');
  seedFile.writeAsStringSync(seed);
  await _chmod600(seedFile);
  return seed;
}
