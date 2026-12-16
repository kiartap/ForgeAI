import 'package:material_ui/material_ui.dart';
import 'package:forgeai_core/forgeai_core.dart';
import '../../state/app_state.dart';
import '../../theme.dart';
import '../../widgets/brand.dart';

/// DSH 风格左侧栏：浅灰底、细分割线、280px 宽（折叠为 56px 图标轨）。
class Sidebar extends StatelessWidget {
  final AppState state;
  final bool collapsed;
  final String activeTab;
  final bool showRight;
  final ValueChanged<String> onOpenDock;
  final VoidCallback onToggleCollapse;
  final VoidCallback onNewSession;
  final VoidCallback onOpenSettings;

  const Sidebar({
    super.key,
    required this.state,
    required this.collapsed,
    required this.activeTab,
    required this.showRight,
    required this.onOpenDock,
    required this.onToggleCollapse,
    required this.onNewSession,
    required this.onOpenSettings,
  });

  @override
  Widget build(BuildContext context) {
    final int msgCount = state.turns.length;
    final String sessionTitle = state.turns
            .where((ChatTurn t) => t.role == 'user')
            .map((ChatTurn t) => t.text.trim())
            .where((String t) => t.isNotEmpty)
            .isEmpty
        ? '新会话'
        : state.turns
            .firstWhere((ChatTurn t) => t.role == 'user' && t.text.trim().isNotEmpty)
            .text
            .replaceAll(RegExp(r'\s+'), ' ')
            .trim();

    return AnimatedContainer(
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeInOutCubic,
      width: collapsed ? 56 : 280,
      decoration: const BoxDecoration(
        color: AppColors.sidebar,
        border: Border(
          right: BorderSide(color: AppColors.line, width: 0.6),
        ),
      ),
      child: ClipRect(
        child: Padding(
          padding: collapsed
              ? const EdgeInsets.fromLTRB(10, 14, 10, 8)
              : const EdgeInsets.fromLTRB(8, 6, 8, 6),
          child: Column(
            children: <Widget>[
              _topBar(),
              const SizedBox(height: 4),
              _newChatButton(),
              const SizedBox(height: 6),
              Expanded(
                child: ListView(
                  padding: const EdgeInsets.symmetric(vertical: 2),
                  children: <Widget>[
                    if (!collapsed) const _SectionLabel('工作台'),
                    _navItem('files', Icons.folder_outlined, '文件与代码'),
                    _navItem('plan', Icons.format_list_bulleted_rounded, '计划与改动',
                        badge: state.lastPlan != null
                            ? '${((state.lastPlan!['tasks'] as List?) ?? <dynamic>[]).length}'
                            : null),
                    _navItem('models', Icons.memory_rounded, '模型'),
                    _navItem('agents', Icons.hub_outlined, '子 Agent'),
                    _navItem('plugins', Icons.extension_outlined, '插件'),
                    const SizedBox(height: 6),
                    if (!collapsed) const _SectionLabel('工作区'),
                    if (!collapsed && state.isRemote)
                      _simpleRow(
                        icon: Icons.dns_outlined,
                        label: '远程 · ${state.remoteHost}',
                        active: true,
                        onTap: () => onOpenDock('models'),
                      )
                    else if (!collapsed)
                      ...state.projects.all.map((Project p) => _simpleRow(
                            icon: Icons.folder_open_outlined,
                            label: p.name,
                            active: p.id == state.projects.active?.id,
                            onTap: () => state.openProject(
                                id: p.id, name: p.name, root: p.rootPath),
                          ))
                    else
                      _simpleRow(
                        icon: Icons.folder_outlined,
                        label: '工作区',
                        active: false,
                        onTap: () => onOpenDock('files'),
                      ),
                    if (!collapsed) ...<Widget>[
                      const SizedBox(height: 6),
                      const _SectionLabel('会话'),
                      _simpleRow(
                        icon: Icons.chat_bubble_outline_rounded,
                        label: sessionTitle,
                        active: true,
                        trailing: msgCount > 0 ? '$msgCount' : null,
                        onTap: () {},
                      ),
                    ],
                  ],
                ),
              ),
              Container(
                decoration: const BoxDecoration(
                  border: Border(top: BorderSide(color: AppColors.line, width: 0.6)),
                ),
                padding: const EdgeInsets.only(top: 6),
                child: Column(
                  children: <Widget>[
                    if (!collapsed)
                      _simpleRow(
                        icon: Icons.settings_outlined,
                        label: '设置',
                        active: false,
                        onTap: onOpenSettings,
                      )
                    else
                      _iconOnly(
                        icon: Icons.settings_outlined,
                        tooltip: '设置',
                        onTap: onOpenSettings,
                      ),
                    if (!collapsed)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(8, 5, 8, 2),
                        child: Row(
                          children: <Widget>[
                            Container(
                              width: 7,
                              height: 7,
                              decoration: const BoxDecoration(
                                color: AppColors.ok,
                                shape: BoxShape.circle,
                              ),
                            ),
                            const SizedBox(width: 7),
                            Expanded(
                              child: Text(
                                state.isRemote
                                    ? state.remoteUrl
                                    : '本地工作区',
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                    fontSize: 11.5, color: AppColors.ink4),
                              ),
                            ),
                          ],
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _topBar() {
    if (collapsed) {
      return Padding(
        padding: const EdgeInsets.only(bottom: 10, top: 4),
        child: Tooltip(
          message: '展开侧栏',
          child: InkWell(
            borderRadius: BorderRadius.circular(8),
            onTap: onToggleCollapse,
            child: const Padding(
              padding: EdgeInsets.all(4),
              child: BrandTile(size: 24),
            ),
          ),
        ),
      );
    }
    return SizedBox(
      height: 38,
      child: Row(
        children: <Widget>[
          const SizedBox(width: 6),
          const BrandTile(size: 24),
          const SizedBox(width: 8),
          const Expanded(
            child: Text(
              'ForgeAI',
              style: TextStyle(
                fontWeight: FontWeight.w500,
                fontSize: 14.5,
                color: AppColors.ink,
              ),
            ),
          ),
          _iconButton(Icons.keyboard_double_arrow_left_rounded, '折叠侧栏',
              onToggleCollapse),
        ],
      ),
    );
  }

  Widget _newChatButton() {
    final Widget child = Container(
      height: 38,
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.lineStrong, width: 0.7),
        boxShadow: const <BoxShadow>[
          BoxShadow(color: Color(0x0A000000), blurRadius: 3, offset: Offset(0, 1)),
        ],
      ),
      child: Row(
        mainAxisAlignment:
            collapsed ? MainAxisAlignment.center : MainAxisAlignment.start,
        children: <Widget>[
          SizedBox(width: collapsed ? 0 : 11),
          const Icon(Icons.edit_outlined, size: 15, color: AppColors.ink),
          if (!collapsed) ...<Widget>[
            const SizedBox(width: 8),
            const Text(
              '新会话',
              style: TextStyle(
                  fontSize: 13.5, fontWeight: FontWeight.w500, color: AppColors.ink),
            ),
          ],
        ],
      ),
    );
    return Padding(
      padding: collapsed ? EdgeInsets.zero : const EdgeInsets.only(bottom: 4),
      child: Tooltip(
        message: collapsed ? '新会话' : '',
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: onNewSession,
          child: SizedBox(
            width: collapsed ? 36 : double.infinity,
            child: child,
          ),
        ),
      ),
    );
  }

  Widget _navItem(String tab, IconData icon, String label, {String? badge}) {
    final bool active = showRight && activeTab == tab;
    final Widget inner = Container(
      height: collapsed ? 36 : 32,
      padding: EdgeInsets.symmetric(horizontal: collapsed ? 0 : 8),
      decoration: BoxDecoration(
        color: active ? AppColors.bgActive : Colors.transparent,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        mainAxisAlignment:
            collapsed ? MainAxisAlignment.center : MainAxisAlignment.start,
        children: <Widget>[
          Icon(icon, size: 16, color: active ? AppColors.ink : AppColors.ink3),
          if (!collapsed) ...<Widget>[
            const SizedBox(width: 9),
            Expanded(
              child: Text(
                label,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: active ? FontWeight.w500 : FontWeight.w400,
                  color: active ? AppColors.ink : AppColors.ink2,
                ),
              ),
            ),
            if (badge != null)
              Text(badge,
                  style: const TextStyle(fontSize: 11, color: AppColors.ink4)),
          ],
        ],
      ),
    );
    return Padding(
      padding: const EdgeInsets.only(bottom: 1),
      child: Tooltip(
        message: collapsed ? label : '',
        child: InkWell(
          borderRadius: BorderRadius.circular(8),
          hoverColor: AppColors.bgHover,
          onTap: () => onOpenDock(tab),
          child: SizedBox(width: collapsed ? 36 : double.infinity, child: inner),
        ),
      ),
    );
  }

  Widget _simpleRow({
    required IconData icon,
    required String label,
    required bool active,
    required VoidCallback onTap,
    String? trailing,
  }) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(8),
      child: InkWell(
        hoverColor: AppColors.bgHover,
        onTap: onTap,
        child: Container(
          height: 32,
          padding: const EdgeInsets.symmetric(horizontal: 8),
          decoration: BoxDecoration(
            color: active ? AppColors.bgActive : Colors.transparent,
            borderRadius: BorderRadius.circular(8),
          ),
          child: Row(
            children: <Widget>[
              Icon(icon, size: 15, color: active ? AppColors.ink : AppColors.ink3),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  label,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: active ? FontWeight.w500 : FontWeight.w400,
                    color: active ? AppColors.ink : AppColors.ink2,
                  ),
                ),
              ),
              if (trailing != null)
                Text(trailing,
                    style: const TextStyle(fontSize: 11, color: AppColors.ink4)),
            ],
          ),
        ),
      ),
    );
  }

  Widget _iconOnly({
    required IconData icon,
    required String tooltip,
    required VoidCallback onTap,
  }) {
    return Tooltip(
      message: tooltip,
      child: InkWell(
        borderRadius: BorderRadius.circular(8),
        onTap: onTap,
        child: SizedBox(
          width: 36,
          height: 36,
          child: Icon(icon, size: 17, color: AppColors.ink3),
        ),
      ),
    );
  }

  Widget _iconButton(IconData icon, String tooltip, VoidCallback onTap) {
    return Tooltip(
      message: tooltip,
      child: InkWell(
        borderRadius: BorderRadius.circular(8),
        hoverColor: AppColors.bgHover,
        onTap: onTap,
        child: SizedBox(
          width: 30,
          height: 30,
          child: Icon(icon, size: 17, color: AppColors.ink3),
        ),
      ),
    );
  }
}

class _SectionLabel extends StatelessWidget {
  final String text;
  const _SectionLabel(this.text);

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 10, 8, 5),
      child: Align(
        alignment: Alignment.centerLeft,
        child: Text(
          text,
          style: const TextStyle(
              fontSize: 11.5, color: AppColors.ink4, fontWeight: FontWeight.w500),
        ),
      ),
    );
  }
}
