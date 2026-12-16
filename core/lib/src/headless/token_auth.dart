/// 无头模式访问 Token 鉴权。
///
/// Token 由程序随机生成或用户配置；安全存储，不进命令行参数、普通日志或网址长期暴露。
/// 支持：
///  - 会话过期（TTL）；
///  - 防暴力：按来源（clientId/IP）统计失败次数并临时锁定，另有全局上限兜底；
///  - 基础请求频率限制：按来源的令牌桶（突发 40 次、每秒补充 20 次）；
///  - 常量时间比较 Token，避免时序侧信道。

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
  final String clientId;
  final DateTime createdAt;
  DateTime lastSeen;

  AuthSession(this.token, this.createdAt, {this.clientId = 'default'})
      : lastSeen = createdAt;
}

class _Bucket {
  double tokens;
  DateTime last;
  _Bucket(this.tokens, this.last);
}

class TokenAuth {
  static const String _tokenKey = 'headless/access_token';
  final SecretStore secrets;
  final Logger logger;
  final Duration sessionTtl;
  final int maxFailures;
  final Duration lockDuration;

  /// 令牌桶容量与每秒补充速率。
  final int burst;
  final double refillPerSecond;

  String? _configuredToken;
  final Map<String, AuthSession> _sessions = <String, AuthSession>{};

  // 按来源记录失败与锁定
  final Map<String, int> _failuresByClient = <String, int>{};
  final Map<String, DateTime> _lockedUntilByClient = <String, DateTime>{};
  int _globalFailures = 0;

  final Map<String, _Bucket> _buckets = <String, _Bucket>{};

  TokenAuth({
    required this.secrets,
    required this.logger,
    this.sessionTtl = const Duration(hours: 12),
    this.maxFailures = 5,
    this.lockDuration = const Duration(minutes: 5),
    this.burst = 40,
    this.refillPerSecond = 20,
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

  /// 常量时间字符串比较。
  bool _constantTimeEquals(String a, String b) {
    final List<int> x = utf8.encode(a);
    final List<int> y = utf8.encode(b);
    int diff = x.length ^ y.length;
    final int n = max(x.length, y.length);
    for (int i = 0; i < n; i++) {
      diff |= (i < x.length ? x[i] : 0) ^ (i < y.length ? y[i] : 0);
    }
    return diff == 0;
  }

  /// 登录校验。成功返回会话 token；失败按来源累计次数并可能锁定。
  String login(String presented, {String clientId = 'default'}) {
    _checkLocked(clientId);
    final String? expected = _configuredToken;
    if (expected == null ||
        expected.isEmpty ||
        !_constantTimeEquals(presented, expected)) {
      final int failures = (_failuresByClient[clientId] ?? 0) + 1;
      _failuresByClient[clientId] = failures;
      _globalFailures += 1;
      logger.warn('auth',
          'failed login attempt from $clientId ($failures/$maxFailures)');
      if (failures >= maxFailures) {
        _lockedUntilByClient[clientId] = DateTime.now().add(lockDuration);
        _failuresByClient[clientId] = 0;
        throw AuthException('too_many_attempts', '失败次数过多，请稍后再试');
      }
      if (_globalFailures >= maxFailures * 10) {
        // 全局兜底：防止大量来源轮换绕过单来源限制。
        _globalFailures = 0;
        _lockedUntilByClient['*'] = DateTime.now().add(lockDuration);
        throw AuthException('too_many_attempts', '失败次数过多，请稍后再试');
      }
      throw AuthException('invalid_token', '访问 Token 错误');
    }
    _failuresByClient[clientId] = 0;
    _globalFailures = 0;
    final String session = _randomToken();
    _sessions[session] =
        AuthSession(session, DateTime.now(), clientId: clientId);
    return session;
  }

  /// 校验会话是否有效 + 令牌桶频率限制。
  void authorize(String session, {String clientId = 'default'}) {
    _checkLocked(clientId);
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

  void _checkLocked(String clientId) {
    for (final String key in <String>[clientId, '*']) {
      final DateTime? until = _lockedUntilByClient[key];
      if (until == null) continue;
      if (DateTime.now().isBefore(until)) {
        throw AuthException('locked', '临时锁定中，请稍后再试');
      }
      _lockedUntilByClient.remove(key);
    }
  }

  void _rateLimit(String clientId) {
    final DateTime now = DateTime.now();
    final _Bucket b =
        _buckets.putIfAbsent(clientId, () => _Bucket(burst.toDouble(), now));
    final double elapsedSec = now.difference(b.last).inMicroseconds / 1e6;
    if (elapsedSec > 0) {
      b.tokens = min(burst.toDouble(), b.tokens + elapsedSec * refillPerSecond);
      b.last = now;
    }
    if (b.tokens < 1) {
      throw AuthException('rate_limited', '请求过于频繁');
    }
    b.tokens -= 1;
  }
}
