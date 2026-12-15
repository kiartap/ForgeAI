/// 无头模式访问 Token 鉴权。
///
/// Token 由程序随机生成或用户配置；安全存储，不进命令行参数、普通日志或网址长期暴露。
/// 支持：会话过期、防暴力（失败次数锁定）、基础请求频率限制。

import 'dart:async';
import 'dart:convert';
import 'dart:math';

import '../security/secret_store.dart';
import '../tools/logger.dart';

class AuthException implements Exception {
  final String code;
  final String message;
  AuthException(this.code, this.message);
  @override
  String toString() => '$code: $message';
}

class AuthSession {
  final String token;
  final DateTime createdAt;
  DateTime lastSeen;
  AuthSession(this.token, this.createdAt) : lastSeen = createdAt;
}

class TokenAuth {
  static const String _tokenKey = 'headless/access_token';
  final SecretStore secrets;
  final Logger logger;
  final Duration sessionTtl;
  final int maxFailures;
  final Duration lockDuration;
  final Duration minRequestInterval;

  String? _configuredToken;
  final Map<String, AuthSession> _sessions = <String, AuthSession>{};
  int _failures = 0;
  DateTime? _lockedUntil;
  final Map<String, DateTime> _lastRequest = <String, DateTime>{};

  TokenAuth({
    required this.secrets,
    required this.logger,
    this.sessionTtl = const Duration(hours: 12),
    this.maxFailures = 5,
    this.lockDuration = const Duration(minutes: 5),
    this.minRequestInterval = const Duration(milliseconds: 100),
  });

  /// 初始化：从安全存储读取，或使用用户配置的 Token。
  Future<void> initialize({String? userConfiguredToken}) async {
    if (userConfiguredToken != null && userConfiguredToken.isNotEmpty) {
      _configuredToken = userConfiguredToken;
      await secrets.setEncrypted(_tokenKey, userConfiguredToken);
      return;
    }
    final String? stored = await secrets.getDecrypted(_tokenKey);
    if (stored != null && stored.isNotEmpty) {
      _configuredToken = stored;
    } else {
      await regenerateToken();
    }
  }

  /// 重新生成 Token，并使所有会话失效。
  Future<String> regenerateToken() async {
    final String token = _randomToken();
    await secrets.setEncrypted(_tokenKey, token);
    _configuredToken = token;
    _sessions.clear();
    logger.info('auth', 'access token regenerated (value hidden)');
    return token;
  }

  /// 仅展示给用户的脱敏提示，不返回明文到日志。
  String get tokenHint {
    final String? t = _configuredToken;
    if (t == null || t.isEmpty) return '(未初始化)';
    return '${t.substring(0, t.length < 4 ? t.length : 4)}…${t.substring(t.length - 2)}';
  }

  String _randomToken() {
    final Random rnd = Random.secure();
    final List<int> bytes = List<int>.generate(32, (_) => rnd.nextInt(256));
    return base64Url.encode(bytes).replaceAll('=', '');
  }

  /// 登录校验。成功返回会话 token；失败累计次数并可能锁定。
  String login(String presented) {
    _checkLocked();
    if (presented != _configuredToken) {
      _failures += 1;
      logger.warn('auth', 'failed login attempt $_failures/$maxFailures');
      if (_failures >= maxFailures) {
        _lockedUntil = DateTime.now().add(lockDuration);
        _failures = 0;
        throw AuthException('too_many_attempts', '失败次数过多，请稍后再试');
      }
      throw AuthException('invalid_token', '访问 Token 错误');
    }
    _failures = 0;
    final String session = _randomToken();
    _sessions[session] = AuthSession(session, DateTime.now());
    return session;
  }

  /// 校验会话是否有效 + 基础频率限制。
  void authorize(String session, {String clientId = 'default'}) {
    _checkLocked();
    _rateLimit(clientId);
    final AuthSession? s = _sessions[session];
    if (s == null) throw AuthException('unauthorized', '未登录或会话无效');
    if (DateTime.now().difference(s.createdAt) > sessionTtl) {
      _sessions.remove(session);
      throw AuthException('session_expired', '会话已过期，请重新登录');
    }
    s.lastSeen = DateTime.now();
  }

  void logout(String session) => _sessions.remove(session);

  void _checkLocked() {
    final DateTime? until = _lockedUntil;
    if (until != null) {
      if (DateTime.now().isBefore(until)) {
        throw AuthException('locked', '临时锁定中，请稍后再试');
      }
      _lockedUntil = null;
    }
  }

  void _rateLimit(String clientId) {
    final DateTime now = DateTime.now();
    final DateTime? last = _lastRequest[clientId];
    if (last != null && now.difference(last) < minRequestInterval) {
      throw AuthException('rate_limited', '请求过于频繁');
    }
    _lastRequest[clientId] = now;
  }
}
