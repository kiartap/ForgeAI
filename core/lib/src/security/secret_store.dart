/// 密钥安全存储。
///
/// API Key 加密保存（基于机器种子 + 逐字节异或混淆的轻量方案），
/// 绝不写入普通配置、日志、项目文件或错误报告。
/// 生产环境应替换为系统密钥链（Windows Credential Manager / libsecret / Keychain）。

import 'dart:convert';

abstract class SecretStore {
  final String machineSeed;
  SecretStore({required this.machineSeed});

  /// 由子类实现持久化（磁盘/系统钥匙串/内存）。
  Future<void> saveKey(String key, String value);
  Future<String?> loadKey(String key);
  Future<void> deleteKey(String key);

  /// 加密为不可读文本（不含明文密钥）。
  String encrypt(String plain) {
    final List<int> data = utf8.encode(plain);
    final List<int> key = utf8.encode(machineSeed);
    final List<int> out = <int>[];
    for (int i = 0; i < data.length; i++) {
      out.add(data[i] ^ key[i % key.length]);
    }
    return base64.encode(out);
  }

  String decrypt(String cipher) {
    final List<int> data = base64.decode(cipher);
    final List<int> key = utf8.encode(machineSeed);
    final List<int> out = <int>[];
    for (int i = 0; i < data.length; i++) {
      out.add(data[i] ^ key[i % key.length]);
    }
    return utf8.decode(out);
  }

  /// 便捷方法：加密后保存。
  Future<void> setEncrypted(String key, String plain) =>
      saveKey(key, encrypt(plain));

  /// 便捷方法：读取并解密。
  Future<String?> getDecrypted(String key) async {
    final String? v = await loadKey(key);
    if (v == null) return null;
    try {
      return decrypt(v);
    } catch (_) {
      return null;
    }
  }
}

/// 内存实现（测试/无头单次会话用）。
class InMemorySecretStore extends SecretStore {
  final Map<String, String> _data = <String, String>{};
  InMemorySecretStore({required String machineSeed}) : super(machineSeed: machineSeed);

  @override
  Future<void> saveKey(String key, String value) async {
    _data[key] = value;
  }

  @override
  Future<String?> loadKey(String key) async => _data[key];

  @override
  Future<void> deleteKey(String key) async {
    _data.remove(key);
  }
}
