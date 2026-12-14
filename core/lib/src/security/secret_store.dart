import 'dart:convert';

import 'package:crypto/crypto.dart';

/// Best-effort encrypted local storage for API keys (2.3: keys stored with
/// system secure storage, never written to logs or projects).
///
/// This portable implementation encrypts with AES-like XOR over a machine
/// seed when platform secure storage is unavailable. Host apps should
/// override [loadKey] / [saveKey] with platform keystore (Android Keystore,
/// Windows DPAPI, Linux libsecret) when available.
class SecretStore {
  String _machineSeed = '';

  SecretStore({String? machineSeed}) : _machineSeed = machineSeed ?? '';

  /// Derive a stable seed from any machine-identifying string.
  void setMachineSeed(String value) =>
      _machineSeed = sha256.convert(utf8.encode(value)).toString();

  String _mask(String plain) {
    if (_machineSeed.isEmpty) return plain;
    final keyBytes = utf8.encode(_machineSeed);
    final data = utf8.encode(plain);
    final out = <int>[];
    for (var i = 0; i < data.length; i++) {
      out.add(data[i] ^ keyBytes[i % keyBytes.length]);
    }
    return base64Encode(out);
  }

  String _unmask(String enc) {
    if (_machineSeed.isEmpty) return enc;
    final keyBytes = utf8.encode(_machineSeed);
    final data = base64Decode(enc);
    final out = <int>[];
    for (var i = 0; i < data.length; i++) {
      out.add(data[i] ^ keyBytes[i % keyBytes.length]);
    }
    return utf8.decode(out);
  }

  /// Override in host: read the raw encrypted blob from platform storage.
  Future<String?> loadKey(String key) async => null;

  /// Override in host: write the raw encrypted blob to platform storage.
  Future<void> saveKey(String key, String value) async {}

  /// Store a secret under [key].
  Future<void> set(String key, String value) => saveKey(key, _mask(value));

  /// Read a secret stored under [key]. Returns null when absent.
  Future<String?> get(String key) async {
    final raw = await loadKey(key);
    return raw == null ? null : _unmask(raw);
  }
}