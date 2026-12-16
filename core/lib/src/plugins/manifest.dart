/// 插件 manifest 校验。
/// 必含：id / name / version / api_version / entry / min_host_version / permissions / description。

import 'dart:convert';

import '../security/permission_policy.dart';

class PluginManifest {
  final String id;
  final String name;
  final String version;
  final int apiVersion;
  final String entry;
  final String minHostVersion;
  final String description;
  final List<Permission> permissions;

  const PluginManifest({
    required this.id,
    required this.name,
    required this.version,
    required this.apiVersion,
    required this.entry,
    required this.minHostVersion,
    required this.description,
    required this.permissions,
  });

  factory PluginManifest.parse(String jsonText) {
    final Map<String, dynamic> m = jsonDecode(jsonText) as Map<String, dynamic>;
    final List<String> requiredFields = <String>[
      'id',
      'name',
      'version',
      'api_version',
      'entry',
      'min_host_version',
      'permissions',
      'description',
    ];
    for (final String f in requiredFields) {
      if (!m.containsKey(f)) {
        throw FormatException('manifest 缺少必填字段: $f');
      }
    }
    final List<dynamic> perms =
        (m['permissions'] as List<dynamic>?) ?? <dynamic>[];
    final List<Permission> parsed = <Permission>[];
    for (final dynamic p in perms) {
      final Permission? perm = PermissionName.fromWire(p.toString());
      if (perm == null) throw FormatException('未知权限: $p');
      parsed.add(perm);
    }
    return PluginManifest(
      id: m['id'] as String,
      name: m['name'] as String,
      version: m['version'] as String,
      apiVersion: (m['api_version'] as num).toInt(),
      entry: m['entry'] as String,
      minHostVersion: m['min_host_version'] as String,
      description: m['description'] as String,
      permissions: parsed,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'name': name,
        'version': version,
        'api_version': apiVersion,
        'entry': entry,
        'min_host_version': minHostVersion,
        'description': description,
        'permissions': permissions.map((Permission p) => p.wireName).toList(),
      };
}
