/// 密钥安全存储。
///
/// 加密方案（v2）：
///  - 主密钥 = PBKDF2-HMAC-SHA256(machineSeed, 固定盐, 迭代)，派生 32 字节；
///  - 数据用 ChaCha20-Poly1305（RFC 8439）认证加密，随机 96-bit nonce，
///    每次写入密文都不同；密文带认证标签，篡改会被拒绝；
///  - 存储文本以 `v2:` 前缀 + base64(nonce||ciphertext||tag) 表示。
///
/// 兼容旧数据：无 `v2:` 前缀的密文按历史 XOR 混淆格式尝试解密（只读兼容）。
/// 生产环境仍建议替换为系统密钥链（Windows Credential Manager / libsecret / Keychain）。

import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'aead.dart';

/// PBKDF2-HMAC-SHA256（RFC 8018）。
List<int> pbkdf2HmacSha256(
  List<int> password,
  List<int> salt,
  int iterations,
  int keyLength,
) {
  final Hmac hmac = Hmac(sha256, password);
  final List<int> out = <int>[];
  int block = 1;
  while (out.length < keyLength) {
    final List<int> saltBlock = <int>[
      ...salt,
      (block >> 24) & 0xFF,
      (block >> 16) & 0xFF,
      (block >> 8) & 0xFF,
      block & 0xFF,
    ];
    List<int> u = hmac.convert(saltBlock).bytes;
    final List<int> t = List<int>.from(u);
    for (int i = 1; i < iterations; i++) {
      u = hmac.convert(u).bytes;
      for (int j = 0; j < t.length; j++) {
        t[j] ^= u[j];
      }
    }
    out.addAll(t);
    block += 1;
  }
  return out.sublist(0, keyLength);
}

abstract class SecretStore {
  /// 派生主密钥用的机器种子（不可为空；旧格式兼容解密时也会用到）。
  final String machineSeed;

  SecretStore({required this.machineSeed}) {
    if (machineSeed.isEmpty) {
      throw ArgumentError.value(machineSeed, 'machineSeed', '不能为空');
    }
  }

  static const String _v2Prefix = 'v2:';
  static const List<int> _kdfSalt = <int>[
    0x46,
    0x6f,
    0x72,
    0x67,
    0x65,
    0x41,
    0x49,
    0x2d,
    0x73,
    0x65,
    0x63,
    0x72,
    0x65,
    0x74,
    0x2d,
    0x76,
    0x32,
    0x2d,
    0x73,
    0x61,
    0x6c,
    0x74,
  ];
  static const int _kdfIterations = 20000;

  static final Map<String, List<int>> _keyCache = <String, List<int>>{};

  List<int> get _key {
    final List<int>? cached = _keyCache[machineSeed];
    if (cached != null) return cached;
    final List<int> key = pbkdf2HmacSha256(
      utf8.encode(machineSeed),
      _kdfSalt,
      _kdfIterations,
      32,
    );
    _keyCache[machineSeed] = key;
    return key;
  }

  /// 由子类实现持久化（磁盘/系统钥匙串/内存）。
  Future<void> saveKey(String key, String value);
  Future<String?> loadKey(String key);
  Future<void> deleteKey(String key);

  /// 加密为不可读文本（v2 AEAD，带随机 nonce 与认证标签）。
  String encrypt(String plain) {
    final ChaCha20Poly1305 aead = ChaCha20Poly1305(_key);
    final List<int> blob = aead.encrypt(utf8.encode(plain));
    return '$_v2Prefix${base64.encode(blob)}';
  }

  /// 解密。v2 密文校验失败会抛出 [AeadException]；旧 XOR 格式只读兼容。
  String decrypt(String cipher) {
    if (cipher.startsWith(_v2Prefix)) {
      final List<int> blob = base64.decode(cipher.substring(_v2Prefix.length));
      final ChaCha20Poly1305 aead = ChaCha20Poly1305(_key);
      return utf8.decode(aead.decrypt(blob));
    }
    return _decryptLegacyXor(cipher);
  }

  /// 历史版本（v1）的 XOR 混淆格式，仅用于读取升级前遗留的密文。
  String _decryptLegacyXor(String cipher) {
    final List<int> data = base64.decode(cipher);
    final List<int> key = utf8.encode(machineSeed);
    if (key.isEmpty) throw const FormatException('invalid legacy cipher');
    final List<int> out = <int>[];
    for (int i = 0; i < data.length; i++) {
      out.add(data[i] ^ key[i % key.length]);
    }
    return utf8.decode(out);
  }

  /// 便捷方法：加密后保存。
  Future<void> setEncrypted(String key, String plain) =>
      saveKey(key, encrypt(plain));

  /// 便捷方法：读取并解密。读取/解密失败返回 null。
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
  InMemorySecretStore({required super.machineSeed});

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
