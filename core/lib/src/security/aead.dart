/// ChaCha20-Poly1305 认证加密（RFC 8439）。
///
/// 纯 Dart 实现、零外部加密依赖：
///  - AEAD_CHACHA20_POLY1305：96-bit nonce，128-bit 认证标签；
///  - 密钥流 ChaCha20（20 轮）；MAC 为 Poly1305（BigInt 实现，适合小体量密钥）；
///  - 随机 nonce 由 [Random.secure] 生成，每次加密都不同。
///
/// 用于 [SecretStore] 加密 API Key 与访问 Token；RFC 8439 §2.8.2 测试向量见
/// `test/hardening_test.dart`。

import 'dart:convert';
import 'dart:math';

class AeadException implements Exception {
  final String message;
  const AeadException(this.message);
  @override
  String toString() => 'AeadException: $message';
}

/// ChaCha20 分组函数。返回 16 个 32-bit 字（小端状态）。
List<int> _chacha20Block(List<int> key32, int counter, List<int> nonce12) {
  const int mask = 0xFFFFFFFF;
  int rotl(int v, int n) => ((v << n) & mask) | (v >> (32 - n));

  int le32(List<int> b, int off) =>
      b[off] | (b[off + 1] << 8) | (b[off + 2] << 16) | (b[off + 3] << 24);

  final List<int> s = List<int>.filled(16, 0);
  // "expand 32-byte k"
  s[0] = 0x61707865;
  s[1] = 0x3320646e;
  s[2] = 0x79622d32;
  s[3] = 0x6b206574;
  for (int i = 0; i < 8; i++) {
    s[4 + i] = le32(key32, i * 4);
  }
  s[12] = counter & mask;
  s[13] = le32(nonce12, 0);
  s[14] = le32(nonce12, 4);
  s[15] = le32(nonce12, 8);

  final List<int> x = List<int>.from(s);
  void qr(int a, int b, int c, int d) {
    x[a] = (x[a] + x[b]) & mask;
    x[d] = rotl(x[d] ^ x[a], 16);
    x[c] = (x[c] + x[d]) & mask;
    x[b] = rotl(x[b] ^ x[c], 12);
    x[a] = (x[a] + x[b]) & mask;
    x[d] = rotl(x[d] ^ x[a], 8);
    x[c] = (x[c] + x[d]) & mask;
    x[b] = rotl(x[b] ^ x[c], 7);
  }

  for (int round = 0; round < 10; round++) {
    // column rounds
    qr(0, 4, 8, 12);
    qr(1, 5, 9, 13);
    qr(2, 6, 10, 14);
    qr(3, 7, 11, 15);
    // diagonal rounds
    qr(0, 5, 10, 15);
    qr(1, 6, 11, 12);
    qr(2, 7, 8, 13);
    qr(3, 4, 9, 14);
  }
  for (int i = 0; i < 16; i++) {
    x[i] = (x[i] + s[i]) & mask;
  }
  return x;
}

List<int> _wordToLe(int w) => <int>[
      w & 0xFF,
      (w >> 8) & 0xFF,
      (w >> 16) & 0xFF,
      (w >> 24) & 0xFF,
    ];

/// ChaCha20 加密/解密（异或密钥流）。[counter] 起始计数。
List<int> _chacha20Xor(
    List<int> key32, List<int> nonce12, List<int> input, int counter) {
  final List<int> out = List<int>.filled(input.length, 0);
  int pos = 0;
  int ctr = counter;
  while (pos < input.length) {
    final List<int> block = _chacha20Block(key32, ctr++, nonce12);
    final List<int> stream = <int>[];
    for (final int w in block) {
      stream.addAll(_wordToLe(w));
    }
    final int n = min(64, input.length - pos);
    for (int i = 0; i < n; i++) {
      out[pos + i] = input[pos + i] ^ stream[i];
    }
    pos += n;
  }
  return out;
}

BigInt _leBytesToBigInt(List<int> bytes) {
  BigInt v = BigInt.zero;
  for (int i = bytes.length - 1; i >= 0; i--) {
    v = (v << 8) | BigInt.from(bytes[i] & 0xFF);
  }
  return v;
}

List<int> _bigIntToLe(BigInt v, int length) {
  final List<int> out = List<int>.filled(length, 0);
  BigInt x = v;
  final BigInt ff = BigInt.from(0xFF);
  for (int i = 0; i < length; i++) {
    out[i] = (x & ff).toInt();
    x = x >> 8;
  }
  return out;
}

/// Poly1305 认证标签（RFC 8439 §2.5）。[key32] 为 32 字节一次性密钥。
List<int> _poly1305(List<int> key32, List<int> msg) {
  final BigInt p = (BigInt.one << 130) - BigInt.from(5);
  final List<int> rBytes = List<int>.from(key32.sublist(0, 16));
  // clamp r
  rBytes[3] &= 15;
  rBytes[7] &= 15;
  rBytes[11] &= 15;
  rBytes[15] &= 15;
  rBytes[4] &= 252;
  rBytes[8] &= 252;
  rBytes[12] &= 252;
  final BigInt r = _leBytesToBigInt(rBytes);
  final BigInt s = _leBytesToBigInt(key32.sublist(16, 32));

  BigInt acc = BigInt.zero;
  for (int off = 0; off < msg.length; off += 16) {
    final int end = min(off + 16, msg.length);
    final List<int> chunk = msg.sublist(off, end);
    final BigInt n =
        _leBytesToBigInt(chunk) + (BigInt.one << (8 * chunk.length));
    acc = ((acc + n) * r) % p;
  }
  final BigInt tag = (acc + s) & ((BigInt.one << 128) - BigInt.one);
  return _bigIntToLe(tag, 16);
}

List<int> _pad16(int len) {
  final int rem = len % 16;
  return rem == 0 ? <int>[] : List<int>.filled(16 - rem, 0);
}

List<int> _polyInput(List<int> aad, List<int> ciphertext) {
  final List<int> out = <int>[
    ...aad,
    ..._pad16(aad.length),
    ...ciphertext,
    ..._pad16(ciphertext.length),
    ..._le64(aad.length),
    ..._le64(ciphertext.length),
  ];
  return out;
}

List<int> _le64(int v) =>
    List<int>.generate(8, (int i) => (v >> (8 * i)) & 0xFF);

class ChaCha20Poly1305 {
  static const int keyLength = 32;
  static const int nonceLength = 12;
  static const int tagLength = 16;

  final List<int> _key;
  final Random _rng;

  ChaCha20Poly1305(List<int> key, {Random? random})
      : _key = List<int>.unmodifiable(key),
        _rng = random ?? Random.secure() {
    if (key.length != keyLength) {
      throw const AeadException('ChaCha20-Poly1305 密钥必须为 32 字节');
    }
  }

  List<int> _polyKey(List<int> nonce) {
    final List<int> block = <int>[];
    for (final int w in _chacha20Block(_key, 0, nonce)) {
      block.addAll(_wordToLe(w));
    }
    return block.sublist(0, 32);
  }

  List<int> _tag(List<int> nonce, List<int> aad, List<int> ciphertext) {
    return _poly1305(_polyKey(nonce), _polyInput(aad, ciphertext));
  }

  /// 加密并认证。输出格式：nonce(12) || ciphertext || tag(16)。
  List<int> encrypt(List<int> plaintext, {List<int> aad = const <int>[]}) {
    final List<int> nonce =
        List<int>.generate(nonceLength, (_) => _rng.nextInt(256));
    return encryptWithNonce(plaintext, nonce, aad: aad);
  }

  /// 使用指定 nonce 加密（RFC 8439 测试向量 / 确定性场景用；生产必须随机 nonce）。
  List<int> encryptWithNonce(List<int> plaintext, List<int> nonce,
      {List<int> aad = const <int>[]}) {
    if (nonce.length != nonceLength) {
      throw const AeadException('ChaCha20-Poly1305 nonce 必须为 12 字节');
    }
    final List<int> ct = _chacha20Xor(_key, nonce, plaintext, 1);
    final List<int> tag = _tag(nonce, aad, ct);
    return <int>[...nonce, ...ct, ...tag];
  }

  /// 校验并解密。失败抛出 [AeadException]。
  List<int> decrypt(List<int> blob, {List<int> aad = const <int>[]}) {
    if (blob.length < nonceLength + tagLength) {
      throw const AeadException('密文过短');
    }
    final List<int> nonce = blob.sublist(0, nonceLength);
    final List<int> ct = blob.sublist(nonceLength, blob.length - tagLength);
    final List<int> tag = blob.sublist(blob.length - tagLength);
    final List<int> expect = _tag(nonce, aad, ct);
    // 常量时间比较
    int diff = 0;
    for (int i = 0; i < tagLength; i++) {
      diff |= tag[i] ^ expect[i];
    }
    if (diff != 0) throw const AeadException('认证标签校验失败');
    return _chacha20Xor(_key, nonce, ct, 1);
  }
}

/// 便捷函数：直接对字符串做 AEAD 封装。返回 base64（nonce||ct||tag）。
String aeadEncryptString(String plain, List<int> key32, {Random? random}) {
  final ChaCha20Poly1305 aead = ChaCha20Poly1305(key32, random: random);
  return base64.encode(aead.encrypt(utf8.encode(plain)));
}

String aeadDecryptString(String blobB64, List<int> key32) {
  final ChaCha20Poly1305 aead = ChaCha20Poly1305(key32);
  return utf8.decode(aead.decrypt(base64.decode(blobB64)));
}
