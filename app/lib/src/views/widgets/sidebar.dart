import 'package:material_ui/material_ui.dart';
import '../../state/app_state.dart';
import '../../theme.dart';
import '../../widgets/brand.dart';

/// 左侧栏：品牌、新建会话、工作区导航、项目列表、设置入口。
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
    return Container(
      width: collapsed ? 60 : 248,
      decoration: const BoxDecoration(
        color: AppColors.sidebar,
        border: Border(right: BorderSide(color: AppColors.line)),
      ),
      child: Column(
        children: <Widget>[
          _header(context),
          if (!collapsed) _newSessionButton() else _newSessionRail(),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.fromLTRB(8, 4, 8, 8),
              children: <Widget>[
                if (!collapsed) const _SectionLabel('工作台'),
                _NavItem(
                  icon: Icons.folder_outlined,
                  label: '项目文件',
                  collapsed: collapsed,
                  active: showRight && activeTab == 'files',
                  onTap: () => onOpenDock('files'),
                ),
                _NavItem(
                  icon: Icons.format_list_bulleted_rounded,
                  label: '执行计划',
                  collapsed: collapsed,
                  badge: state.lastPlan != null
                      ? '${((state.lastPlan!['tasks'] as List?) ?? <dynamic>[]).length}'
                      : null,
                  active: showRight && activeTab == 'plan',
                  onTap: () => onOpenDock('plan'),
                ),
                _NavItem(
                  icon: Icons.alt_route_rounded,
                  label: '改动记录',
                  collapsed: collapsed,
                  badge: state.changeLog.isEmpty
                      ? null
                      : '${state.changeLog.length}',
                  active: showRight && activeTab == 'changes',
                  onTap: () => onOpenDock('changes'),
                ),
                _NavItem(
                  icon: Icons.extension_outlined,
                  label: '插件与工具',
                  collapsed: collapsed,
                  badge: '${state.toolCount}',
                  active: showRight && activeTab == 'plugins',
                  onTap: () => onOpenDock('plugins'),
                ),
                _NavItem(
                  icon: Icons.memory_rounded,
                  label: '模型设置',
                  collapsed: collapsed,
                  active: showRight && activeTab == 'models',
                  onTap: () => onOpenDock('models'),
                ),
                _NavItem(
                  icon: Icons.hub_outlined,
                  label: 'Agent 分配',
                  collapsed: collapsed,
                  active: showRight && activeTab == 'agents',
                  onTap: () => onOpenDock('agents'),
                ),
                const SizedBox(height: 10),
                if (!collapsed) const _SectionLabel('工作区'),
                if (!collapsed && state.isRemote)
                  _ProjectItem(
                    name: '远程 · ${state.remoteHost}',
                    path: state.remoteUrl,
                    active: true,
                    onTap: () {},
                  ),
                if (!collapsed && !state.isRemote)
                  ...state.projects.all.map((p) => _ProjectItem(
                        name: p.name,
                        path: p.rootPath,
                        active: p.id == state.projects.active?.id,
                        onTap: () => state.openProject(
                          id: p.id,
                          name: p.name,
                          root: p.rootPath,
                        ),
                      )),
                if (collapsed)
                  Tooltip(
                    message: state.projects.active?.name ?? '工作区',
                    child: const Padding(
                      padding: EdgeInsets.symmetric(vertical: 8),
                      child: Icon(Icons.folder_special_outlined,
                          size: 18, color: AppColors.ink3),
                    ),
                  ),
              ],
            ),
          ),
          Container(
            decoration: const BoxDecoration(
              border: Border(top: BorderSide(color: AppColors.line)),
            ),
            padding: const EdgeInsets.all(8),
            child: Row(
              mainAxisAlignment: collapsed
                  ? MainAxisAlignment.center
                  : MainAxisAlignment.start,
              children: <Widget>[
                _NavItem(
                  icon: Icons.settings_outlined,
                  label: '设置',
                  collapsed: collapsed,
                  active: false,
                  onTap: onOpenSettings,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _header(BuildContext context) {
    return Container(
      height: 52,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: Row(
        children: <Widget>[
          const BrandTile(size: 28),
          if (!collapsed) ...<Widget>[
            const SizedBox(width: 9),
            const Text(
              'ForgeAI',
              style: TextStyle(
                fontWeight: FontWeight.w700,
                fontSize: 15,
                letterSpacing: -0.2,
              ),
            ),
            const SizedBox(width: 5),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
              decoration: BoxDecoration(
                color: AppColors.accentSoft,
                borderRadius: BorderRadius.circular(5),
              ),
              child: const Text(
                'beta',
                style: TextStyle(
                  fontSize: 9.5,
                  fontWeight: FontWeight.w700,
                  color: AppColors.accent,
                ),
              ),
            ),
            const Spacer(),
          ],
          if (!collapsed)
            IconButton(
              onPressed: onToggleCollapse,
              icon: const Icon(Icons.last_page_rounded,
                  size: 17, color: AppColors.ink3),
              tooltip: '折叠侧栏',
              splashRadius: 16,
              constraints: const BoxConstraints.tightFor(width: 30, height: 30),
              padding: EdgeInsets.zero,
            ),
        ],
      ),
    );
  }

  Widget _newSessionButton() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 10),
      child: Material(
        color: Colors.white,
        borderRadius: BorderRadius.circular(9),
        child: InkWell(
          borderRadius: BorderRadius.circular(9),
          onTap: onNewSession,
          child: Container(
            height: 36,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(9),
              border: Border.all(color: AppColors.lineStrong),
              boxShadow: const <BoxShadow>[
                BoxShadow(
                  color: Color(0x0D101828),
                  blurRadius: 2,
                  offset: Offset(0, 1),
                ),
              ],
            ),
            child: const Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: <Widget>[
                Icon(Icons.add_rounded, size: 17, color: AppColors.ink2),
                SizedBox(width: 5),
                Text(
                  '新建会话',
                  style: TextStyle(
                    fontWeight: FontWeight.w600,
                    fontSize: 12.5,
                    color: AppColors.ink2,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _newSessionRail() {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: IconButton(
        onPressed: onNewSession,
        tooltip: '新建会话',
        icon: const Icon(Icons.add_rounded, size: 20),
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
      padding: const EdgeInsets.fromLTRB(10, 14, 10, 6),
      child: Text(
        text,
        style: const TextStyle(
          fontSize: 10.5,
          fontWeight: FontWeight.w700,
          color: AppColors.ink4,
          letterSpacing: 1.2,
        ),
      ),
    );
  }
}

class _NavItem extends StatelessWidget {
  final IconData icon;
  final String label;
  final bool collapsed;
  final bool active;
  final String? badge;
  final VoidCallback onTap;

  const _NavItem({
    required this.icon,
    required this.label,
    required this.collapsed,
    required this.active,
    this.badge,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final Widget content = Container(
      height: 36,
      padding: EdgeInsets.symmetric(horizontal: collapsed ? 0 : 10),
      decoration: BoxDecoration(
        color: active ? AppColors.bgActive : Colors.transparent,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        mainAxisAlignment:
            collapsed ? MainAxisAlignment.center : MainAxisAlignment.start,
        children: <Widget>[
          Icon(icon,
              size: 17,
              color: active ? AppColors.accent : AppColors.ink3),
          if (!collapsed) ...<Widget>[
            const SizedBox(width: 9),
            Expanded(
              child: Text(
                label,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: active ? FontWeight.w600 : FontWeight.w400,
                  color: active ? AppColors.ink : AppColors.ink2,
                ),
              ),
            ),
            if (badge != null)
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                decoration: BoxDecoration(
                  color: AppColors.bgMuted,
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  badge!,
                  style: const TextStyle(
                      fontSize: 10.5, color: AppColors.ink3),
                ),
              ),
          ],
        ],
      ),
    );
    final Widget tappable = Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(8),
        hoverColor: AppColors.bgHover,
        onTap: onTap,
        child: content,
      ),
    );
    if (collapsed) return Tooltip(message: label, child: tappable);
    return Padding(
      padding: const EdgeInsets.only(bottom: 1),
      child: tappable,
    );
  }
}

class _ProjectItem extends StatelessWidget {
  final String name;
  final String path;
  final bool active;
  final VoidCallback onTap;

  const _ProjectItem({
    required this.name,
    required this.path,
    required this.active,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: path,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(8),
          hoverColor: AppColors.bgHover,
          onTap: onTap,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            margin: const EdgeInsets.only(bottom: 2),
            decoration: BoxDecoration(
              color: active ? AppColors.bgActive : Colors.transparent,
              borderRadius: BorderRadius.circular(8),
            ),
            child: Row(
              children: <Widget>[
                Container(
                  width: 7,
                  height: 7,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: active ? AppColors.ok : AppColors.ink4,
                  ),
                ),
                const SizedBox(width: 9),
                Expanded(
                  child: Text(
                    name,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12.5,
                      color: AppColors.ink2,
                      fontWeight: active ? FontWeight.w600 : FontWeight.w400,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}