/// 无头服务配置。
/// 默认只监听本机回环地址，不默认暴露到公网。

import 'dart:convert';

class ServerConfig {
  String host;
  int port;
  bool https;
  String? certPath;
  String? keyPath;
  String? reverseProxyHeader; // 反向代理传递真实 IP 的头
  bool allowLan; // 是否允许局域网访问（默认 false）

  ServerConfig({
    this.host = '127.0.0.1',
    this.port = 8787,
    this.https = false,
    this.certPath,
    this.keyPath,
    this.reverseProxyHeader,
    this.allowLan = false,
  });

  /// 配置监听地址。若绑定到 0.0.0.0 会给出风险提示。
  void setListenAddress(String address, {bool confirmed = false}) {
    final bool isWildcard = address == '0.0.0.0' || address == '::';
    if (isWildcard && !confirmed) {
      throw StateError('绑定到所有网卡会暴露到网络，需用户确认');
    }
    host = address;
    allowLan = isWildcard;
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'host': host,
        'port': port,
        'https': https,
        'cert_path': certPath,
        'key_path': keyPath,
        'reverse_proxy_header': reverseProxyHeader,
        'allow_lan': allowLan,
      };

  factory ServerConfig.fromJson(Map<String, dynamic> j) => ServerConfig(
        host: j['host'] as String? ?? '127.0.0.1',
        port: (j['port'] as num?)?.toInt() ?? 8787,
        https: j['https'] as bool? ?? false,
        certPath: j['cert_path'] as String?,
        keyPath: j['key_path'] as String?,
        reverseProxyHeader: j['reverse_proxy_header'] as String?,
        allowLan: j['allow_lan'] as bool? ?? false,
      );

  String toJsonString() => jsonEncode(toJson());

  /// 生成的访问地址（供用户复制）。
  String get accessUrl =>
      '${https ? 'https' : 'http'}://${host == '0.0.0.0' ? 'localhost' : host}:$port';
}
