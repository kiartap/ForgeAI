import 'dart:convert';

import '../agents/tool.dart';

/// Parsed manifest.json for a plugin (2.4).
class PluginManifest {
  final String id;
  final String name;
  final String version;
  final int apiVersion;
  final String entry;
  final List<Permission> permissions;
  final String minHostVersion;
  final String? description;

  PluginManifest({
    required this.id,
    required this.name,
    required this.version,
    required this.apiVersion,
    required this.entry,
    required this.permissions,
    required this.minHostVersion,
    this.description,
  });

  factory PluginManifest.fromJson(Map<String, Object?> json) {
    final id = json['id'] as String?;
    final name = json['name'] as String?;
    final version = json['version'] as String?;
    final apiVersion = json['api_version'];
    final entry = json['entry'] as String?;
    final minHost = json['min_host_version'] as String?;
    final perms = (json['permissions'] as List? ?? const [])
        .map((e) => Permission.values.byName(e.toString().split('.').last))
        .toList();

    if (id == null || name == null || version == null ||
        apiVersion == null || entry == null || minHost == null) {
      throw const FormatException('manifest missing required field(s)');
    }
    return PluginManifest(
      id: id,
      name: name,
      version: version,
      apiVersion: (apiVersion as num).toInt(),
      entry: entry,
      permissions: perms,
      minHostVersion: minHost,
      description: json['description'] as String?,
    );
  }

  factory PluginManifest.parse(String raw) =>
      PluginManifest.fromJson(jsonDecode(raw) as Map<String, Object?>);
}