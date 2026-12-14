import '../agents/tool.dart';
import 'manifest.dart';

/// Lifecycle states for a plugin (2.4: install -> validate -> enable ->
/// disable -> uninstall).
enum PluginState { installed, enabled, disabled, failed }

class Plugin {
  final PluginManifest manifest;
  final String rootDir;
  PluginState state;

  Plugin({required this.manifest, required this.rootDir, this.state = PluginState.installed});

  bool get isEnabled => state == PluginState.enabled;

  /// Host-side permission check: all declared permissions must be granted,
  /// otherwise the plugin stays disabled (5: unauthorized plugins cannot
  /// touch files/network/terminal).
  bool validatePermissions(Set<Permission> granted) =>
      manifest.permissions.every(granted.contains);
}