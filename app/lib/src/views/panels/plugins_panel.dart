import 'package:material_ui/material_ui.dart';
import 'package:forgeai_core/forgeai_core.dart' as core;
import '../../state/app_state.dart';
import '../../theme.dart';

/// 插件与工具面板：插件安装/授权/加载/卸载 + 已注册工具列表。
class PluginsPanel extends StatefulWidget {
  final AppState state;
  const PluginsPanel({super.key, required this.state});

  @override
  State<PluginsPanel> createState() => _PluginsPanelState();
}

class _PluginsPanelState extends State<PluginsPanel> {
  final TextEditingController _manifest = TextEditingController();
  String? _hint;
  bool _busy = false;

  @override
  void dispose() {
    _manifest.dispose();
    super.dispose();
  }

  Widget _remoteView(AppState s) {
    final List<Map<String, dynamic>> plugins = s.remotePlugins;
    final List<Map<String, dynamic>> tools = s.remoteTools;
    return ListView(
      padding: const EdgeInsets.all(14),
      children: <Widget>[
        Row(
          children: <Widget>[
            const Expanded(child: _SecTitle('远端插件（只读）')),
            _SmallBtn(label: '刷新', onTap: () => s.refreshRemotePlugins()),
          ],
        ),
        const Text(
          '远程模式下插件由服务端管理，新增/授权请在服务端或网页控制台操作。',
          style: TextStyle(fontSize: 11.5, color: AppColors.ink4),
        ),
        const SizedBox(height: 8),
        if (plugins.isEmpty)
          const _EmptyBox('远端尚未安装插件')
        else
          ...plugins.map((Map<String, dynamic> p) => Container(
                margin: const EdgeInsets.only(bottom: 8),
                padding: const EdgeInsets.all(11),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(11),
                  border: Border.all(color: AppColors.line),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Row(
                      children: <Widget>[
                        const Icon(Icons.extension_outlined,
                            size: 15, color: AppColors.ink3),
                        const SizedBox(width: 7),
                        Expanded(
                          child: Text(
                            '${p['name'] ?? p['id']}  v${p['version'] ?? ''}',
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                                fontSize: 12.5, fontWeight: FontWeight.w600),
                          ),
                        ),
                        Text('${p['phase'] ?? ''}',
                            style: const TextStyle(
                                fontSize: 11, color: AppColors.ink3)),
                      ],
                    ),
                    if (((p['permissions'] as List?) ?? <dynamic>[])
                        .isNotEmpty) ...<Widget>[
                      const SizedBox(height: 5),
                      Text(
                        ((p['permissions'] as List?) ?? <dynamic>[])
                            .map((dynamic e) => e.toString())
                            .join(' · '),
                        style: const TextStyle(
                            fontSize: 11, color: AppColors.ink4),
                      ),
                    ],
                  ],
                ),
              )),
        const SizedBox(height: 16),
        _SecTitle('远端工具（${tools.length}）'),
        if (tools.isEmpty)
          const _EmptyBox('远端暂无已注册工具')
        else
          ...tools.map((Map<String, dynamic> t) => Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Row(
                  children: <Widget>[
                    Expanded(
                      child: Text('${t['name'] ?? ''}',
                          style: const TextStyle(
                              fontFamily: 'monospace', fontSize: 11.5)),
                    ),
                    Expanded(
                      flex: 2,
                      child: Text(
                        '${t['description'] ?? ''}',
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                            fontSize: 11, color: AppColors.ink4),
                      ),
                    ),
                  ],
                ),
              )),
      ],
    );
  }

  Future<void> _install() async {
    final String raw = _manifest.text.trim();
    if (raw.isEmpty) {
      setState(() => _hint = '请粘贴 manifest JSON');
      return;
    }
    try {
      final core.PluginState s = widget.state.installPlugin(raw);
      _manifest.clear();
      setState(() => _hint = '已安装 ${s.manifest.name}（待授权）');
    } catch (e) {
      setState(() => _hint = '安装失败：$e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final AppState s = widget.state;
    if (s.isRemote) return _remoteView(s);
    final List<core.PluginState> plugins = s.pluginManager.all;
    final List<core.RegisteredTool> tools = s.toolRegistry.all;

    return ListView(
      padding: const EdgeInsets.all(14),
      children: <Widget>[
        const _SecTitle('已安装插件'),
        if (plugins.isEmpty)
          const _EmptyBox('尚未安装插件')
        else
          ...plugins.map((core.PluginState p) => _pluginCard(p)),
        const SizedBox(height: 16),
        const _SecTitle('安装插件'),
        TextField(
          controller: _manifest,
          maxLines: 4,
          minLines: 3,
          style: const TextStyle(fontFamily: 'monospace', fontSize: 11.5),
          decoration: const InputDecoration(
            hintText:
                '{"id":"...","name":"...","version":"1.0.0","api_version":"1","entry":"...","min_host_version":"0.1.0","permissions":[],"description":"..."}',
            hintMaxLines: 3,
          ),
        ),
        const SizedBox(height: 8),
        Row(
          children: <Widget>[
            ElevatedButton(
              onPressed: _install,
              style: ElevatedButton.styleFrom(
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                minimumSize: Size.zero,
                textStyle: const TextStyle(fontSize: 12),
              ),
              child: const Text('安装插件'),
            ),
            const SizedBox(width: 8),
            const Expanded(
              child: Text(
                '插件目录 ~/ForgeAI/data/plugins',
                style: TextStyle(fontSize: 11, color: AppColors.ink4),
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
        if (_hint != null)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(_hint!,
                style: const TextStyle(fontSize: 11.5, color: AppColors.ink3)),
          ),
        const SizedBox(height: 18),
        _SecTitle('已注册工具（${tools.length}）'),
        ...tools.map((core.RegisteredTool t) => Container(
              margin: const EdgeInsets.only(bottom: 6),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(9),
                border: Border.all(color: AppColors.line),
              ),
              child: Row(
                children: <Widget>[
                  Expanded(
                    child: Text(
                      t.name,
                      style: const TextStyle(
                        fontFamily: 'monospace',
                        fontSize: 11.5,
                        fontWeight: FontWeight.w600,
                        color: AppColors.ink2,
                      ),
                    ),
                  ),
                  Expanded(
                    flex: 2,
                    child: Text(
                      t.description,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style:
                          const TextStyle(fontSize: 11, color: AppColors.ink3),
                    ),
                  ),
                  const SizedBox(width: 6),
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                    decoration: BoxDecoration(
                      color: t.isLocal
                          ? AppColors.purpleSoft
                          : AppColors.accentSoft,
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Text(
                      t.isLocal ? '内置' : t.pluginId,
                      style: TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.w600,
                        color: t.isLocal ? AppColors.purple : AppColors.accent,
                      ),
                    ),
                  ),
                ],
              ),
            )),
      ],
    );
  }

  Widget _pluginCard(core.PluginState p) {
    final String phase = p.phase.name;
    final Color phaseColor = phase == 'running' || phase == 'initialized'
        ? AppColors.ok
        : phase == 'crashed'
            ? AppColors.err
            : AppColors.accent;
    final Color phaseBg = phase == 'running' || phase == 'initialized'
        ? AppColors.okSoft
        : phase == 'crashed'
            ? AppColors.errSoft
            : AppColors.accentSoft;
    final bool authorized = p.phase == core.PluginPhase.authorized ||
        p.phase == core.PluginPhase.initialized ||
        p.phase == core.PluginPhase.running ||
        p.phase == core.PluginPhase.disabled;

    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(11),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(11),
        border: Border.all(color: AppColors.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Expanded(
                child: Text(
                  '${p.manifest.name} v${p.manifest.version}',
                  style: const TextStyle(
                      fontSize: 12.5, fontWeight: FontWeight.w600),
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                decoration: BoxDecoration(
                  color: phaseBg,
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text(
                  phase,
                  style: TextStyle(
                      fontSize: 10.5,
                      fontWeight: FontWeight.w600,
                      color: phaseColor),
                ),
              ),
            ],
          ),
          if (p.manifest.description.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 3),
              child: Text(
                p.manifest.description,
                style: const TextStyle(fontSize: 11.5, color: AppColors.ink3),
              ),
            ),
          if (p.manifest.permissions.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Wrap(
                spacing: 4,
                runSpacing: 4,
                children: p.manifest.permissions
                    .map((core.Permission perm) => Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 6, vertical: 2),
                          decoration: BoxDecoration(
                            color: AppColors.bgMuted,
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Text(
                            perm.wireName,
                            style: const TextStyle(
                                fontSize: 10, color: AppColors.ink3),
                          ),
                        ))
                    .toList(growable: false),
              ),
            ),
          if (p.lastError != null)
            Padding(
              padding: const EdgeInsets.only(top: 5),
              child: Text(
                p.lastError!,
                style: const TextStyle(fontSize: 11, color: AppColors.err),
              ),
            ),
          const SizedBox(height: 8),
          Row(
            children: <Widget>[
              if (!authorized)
                _SmallBtn(
                  label: '授权并加载',
                  primary: true,
                  onTap: _busy ? null : () => _authorizeAndLoad(p),
                ),
              if (authorized && p.phase != core.PluginPhase.running)
                _SmallBtn(
                  label: '加载',
                  primary: true,
                  onTap: _busy ? null : () => _load(p),
                ),
              if (p.phase == core.PluginPhase.running)
                _SmallBtn(
                  label: '禁用',
                  onTap: () {
                    widget.state.disablePlugin(p.manifest.id);
                    setState(() {});
                  },
                ),
              if (p.phase != core.PluginPhase.unloaded && authorized)
                _SmallBtn(
                  label: '卸载',
                  onTap: _busy
                      ? null
                      : () async {
                          await widget.state.unloadPlugin(p.manifest.id);
                          if (mounted) setState(() {});
                        },
                ),
            ],
          ),
        ],
      ),
    );
  }

  Future<void> _authorizeAndLoad(core.PluginState p) async {
    widget.state.authorizePlugin(
      p.manifest.id,
      p.manifest.permissions.map((core.Permission e) => e.wireName),
    );
    await _load(p);
  }

  Future<void> _load(core.PluginState p) async {
    setState(() => _busy = true);
    try {
      final core.PluginLoadResult? r =
          await widget.state.loadPlugin(p.manifest.id, p.manifest.entry);
      if (mounted) {
        setState(() {
          _busy = false;
          _hint = r == null
              ? '无返回'
              : r.ok
                  ? '已加载 ${p.manifest.name}'
                  : '加载失败：${r.error ?? r.phase}';
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _hint = '加载失败：$e';
        });
      }
    }
  }
}

class _SecTitle extends StatelessWidget {
  final String text;
  const _SecTitle(this.text);

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Text(
        text,
        style: const TextStyle(
          fontSize: 11.5,
          fontWeight: FontWeight.w700,
          color: AppColors.ink4,
          letterSpacing: 0.4,
        ),
      ),
    );
  }
}

class _EmptyBox extends StatelessWidget {
  final String text;
  const _EmptyBox(this.text);

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 22),
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: AppColors.bgSubtle,
        borderRadius: BorderRadius.circular(11),
        border: Border.all(color: AppColors.line),
      ),
      child: Text(text,
          style: const TextStyle(fontSize: 12, color: AppColors.ink4)),
    );
  }
}

class _SmallBtn extends StatelessWidget {
  final String label;
  final VoidCallback? onTap;
  final bool primary;
  const _SmallBtn({required this.label, this.onTap, this.primary = false});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(right: 6),
      child: Material(
        color: primary ? AppColors.accent : AppColors.bgMuted,
        borderRadius: BorderRadius.circular(7),
        child: InkWell(
          borderRadius: BorderRadius.circular(7),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
            child: Text(
              label,
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: primary ? FontWeight.w600 : FontWeight.w500,
                color: primary
                    ? Colors.white
                    : (onTap == null ? AppColors.ink4 : AppColors.ink2),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
