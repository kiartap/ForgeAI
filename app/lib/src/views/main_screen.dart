import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:forgeai_core/forgeai_core.dart';
import '../state/app_state.dart';
import '../state/update_service.dart';
import '../theme.dart';
import '../widgets/brand.dart';
import 'panels/agents_panel.dart';
import 'panels/changes_panel.dart';
import 'panels/conversation_panel.dart';
import 'panels/file_panel.dart';
import 'panels/models_panel.dart';
import 'panels/plan_panel.dart';
import 'panels/plugins_panel.dart';
import 'settings_dialog.dart';
import 'dialogs/pick_image_dialog.dart';
import 'widgets/composer.dart';
import 'widgets/sidebar.dart';

/// 主界面：DSH 风格灰白工作台。
/// 左侧栏（280px，可折叠为 56px 图标轨）+ 中间会话流 / Hero 大输入框
/// + 右侧滑出面板（文件 / 计划 / 模型 / 子 Agent / 插件）。
class MainScreen extends StatefulWidget {
  final AppState state;
  const MainScreen({super.key, required this.state});

  @override
  State<MainScreen> createState() => _MainScreenState();
}

class _MainScreenState extends State<MainScreen> {
  final TextEditingController _requirement = TextEditingController();
  final FocusNode _inputFocus = FocusNode();
  bool _showRight = false;
  bool _collapsed = false;
  bool _planMode = false;
  bool _autoApply = false;
  bool _startupUpdateChecked = false;
  String _dockTab = 'files';
  String? _pendingOpenFile;

  AppState get _s => widget.state;

  @override
  void initState() {
    super.initState();
    _s.confirmDialog = _confirmDialog;
    WidgetsBinding.instance.addPostFrameCallback((_) => _checkStartupUpdate());
  }

  @override
  void dispose() {
    _requirement.dispose();
    _inputFocus.dispose();
    super.dispose();
  }

  /// 每次启动软件时检查更新；有新版本就弹出提示，由用户选择更新或暂不更新。
  Future<void> _checkStartupUpdate() async {
    if (!mounted || _startupUpdateChecked) return;
    _startupUpdateChecked = true;
    if (UpdateService.startupCheckDisabled) return;

    String tag;
    try {
      tag = await UpdateService.checkLatest();
    } catch (_) {
      return;
    }
    if (!mounted) return;
    if (UpdateService.compareVersions(tag, UpdateService.currentVersion) <= 0) {
      return;
    }

    final bool? shouldUpdate = await showDialog<bool>(
      context: context,
      barrierDismissible: true,
      builder: (BuildContext ctx) => AlertDialog(
        backgroundColor: Colors.white,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: const Row(
          children: <Widget>[
            Icon(Icons.system_update_alt, color: AppColors.ink, size: 20),
            SizedBox(width: 8),
            Text('发现新版本', style: TextStyle(fontSize: 15)),
          ],
        ),
        content: SizedBox(
          width: 380,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(
                'ForgeAI $tag 已发布，当前版本 v${UpdateService.currentVersion}。',
                style: const TextStyle(
                    fontSize: 13, color: AppColors.ink2, height: 1.6),
              ),
              const SizedBox(height: 8),
              const Text(
                '更新只替换程序文件，~/ForgeAI 下的工作区与会话数据不会丢失。',
                style:
                    TextStyle(fontSize: 12, color: AppColors.ink3, height: 1.6),
              ),
            ],
          ),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('暂不更新'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('立即更新'),
          ),
        ],
      ),
    );
    if (shouldUpdate == true && mounted) {
      await _runUpdate(tag);
    }
  }

  Future<void> _runUpdate(String tag) async {
    if (!mounted) return;
    final ValueNotifier<String> progress = ValueNotifier<String>('正在下载 $tag …');
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (BuildContext ctx) => AlertDialog(
        backgroundColor: Colors.white,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: const Text('正在更新', style: TextStyle(fontSize: 15)),
        content: SizedBox(
          width: 340,
          child: ValueListenableBuilder<String>(
            valueListenable: progress,
            builder: (BuildContext _, String message, Widget? __) {
              return Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  const LinearProgressIndicator(
                      minHeight: 4, color: AppColors.ink),
                  const SizedBox(height: 12),
                  Text(
                    message,
                    style: const TextStyle(
                        fontSize: 12.5, color: AppColors.ink3, height: 1.5),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
    try {
      final Directory stage = await UpdateService.downloadAndStage(
        tag,
        onProgress: (int got, int total) {
          if (total > 0) {
            final int pct = (got * 100 / total).clamp(0, 100).round();
            progress.value =
                '正在下载 $pct%（${(got / 1048576).toStringAsFixed(1)} / ${(total / 1048576).toStringAsFixed(1)} MB）';
          } else {
            progress.value = '正在下载 ${(got / 1048576).toStringAsFixed(1)} MB';
          }
        },
      );
      progress.value = '下载完成，正在启动更新程序…';
      await UpdateService.applyAndRestart(stage);
      progress.value = '更新程序已启动，应用即将重启…';
      await Future<void>.delayed(const Duration(milliseconds: 800));
      exit(0);
    } catch (e) {
      if (mounted) {
        Navigator.of(context, rootNavigator: true).pop();
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(
          SnackBar(content: Text('更新失败：$e')),
        );
      }
    } finally {
      progress.dispose();
    }
  }

  Future<bool> _confirmDialog(String path, String op, String detail) async {
    if (!mounted) return false;
    final bool? ok = await showDialog<bool>(
      context: context,
      builder: (BuildContext ctx) => AlertDialog(
        backgroundColor: Colors.white,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: const Row(
          children: <Widget>[
            Icon(Icons.warning_amber_rounded, color: AppColors.warn, size: 20),
            SizedBox(width: 8),
            Text('危险操作确认', style: TextStyle(fontSize: 15)),
          ],
        ),
        content: SizedBox(
          width: 380,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(11),
                decoration: BoxDecoration(
                  color: AppColors.warnSoft,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: const Color(0xFFF0DFC2)),
                ),
                child: Text(detail,
                    style: const TextStyle(
                        fontSize: 12.5, color: Color(0xFF7C4A08))),
              ),
              const SizedBox(height: 8),
              Text(
                '操作：$op · 路径：$path',
                style: const TextStyle(
                    fontSize: 11.5,
                    color: AppColors.ink3,
                    fontFamily: 'monospace'),
              ),
            ],
          ),
        ),
        actions: <Widget>[
          OutlinedButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('拒绝'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: AppColors.err),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('允许执行'),
          ),
        ],
      ),
    );
    return ok ?? false;
  }

  void _submit() {
    final String text = _requirement.text.trim();
    final bool hasImages = _s.draftAttachments.isNotEmpty;
    if ((text.isEmpty && !hasImages) || _s.busy) return;
    _requirement.clear();
    _s.submitRequirement(text.isEmpty ? '看看我发的图片' : text,
        planMode: _planMode, autoApply: _autoApply);
  }

  /// 选图片：与网页端粘贴/拖拽同一个语义，只是入口不同。
  Future<void> _pickImage() async {
    final String? root = _s.workspace?.project.rootPath;
    if (root == null) return;
    final String? rel = await pickProjectImage(context, rootPath: root);
    if (rel != null) _s.addAttachment(rel);
  }

  void _openDock(String tab) {
    setState(() {
      if (_showRight && _dockTab == tab) {
        _showRight = false;
      } else {
        _dockTab = tab;
        _showRight = true;
      }
    });
  }

  void _openSettings({String tab = 'general'}) {
    showDialog<void>(
      context: context,
      builder: (_) => SettingsDialog(state: _s, initialTab: tab),
    );
  }

  void _openFileFromChat(String path) {
    setState(() {
      _pendingOpenFile = path;
      _dockTab = 'files';
      _showRight = true;
    });
  }

  String get _conversationTitle {
    final ChatTurn? first = _s.turns
        .where((ChatTurn t) => t.role == 'user' && t.text.trim().isNotEmpty)
        .firstOrNull;
    if (first == null) return '新会话';
    final String clean = first.text.replaceAll(RegExp(r'\s+'), ' ').trim();
    return clean.length > 40 ? '${clean.substring(0, 40)}…' : clean;
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _s,
      builder: (BuildContext context, Widget? _) {
        if (!_s.ready) return _splash();
        if (_s.initError.isNotEmpty) return _error(_s.initError);
        return Scaffold(
          backgroundColor: AppColors.bg,
          body: Stack(
            children: <Widget>[
              Row(
                children: <Widget>[
                  Sidebar(
                    state: _s,
                    collapsed: _collapsed,
                    activeTab: _dockTab,
                    showRight: _showRight,
                    onOpenDock: _openDock,
                    onToggleCollapse: () =>
                        setState(() => _collapsed = !_collapsed),
                    onNewSession: () {
                      _s.clearConversation();
                      _requirement.clear();
                      setState(() {});
                      _inputFocus.requestFocus();
                    },
                    onOpenSettings: () => _openSettings(),
                  ),
                  Expanded(child: _centerColumn()),
                ],
              ),
              if (_showRight) _rightPanel(),
            ],
          ),
        );
      },
    );
  }

  Widget _centerColumn() {
    final bool empty = _s.turns.isEmpty;
    return Column(
      children: <Widget>[
        _centerHeader(),
        Expanded(
          child: empty
              ? _hero()
              : ChatView(
                  state: _s,
                  onOpenFile: _openFileFromChat,
                ),
        ),
        if (!empty)
          Composer(
            state: _s,
            controller: _requirement,
            onSubmit: _submit,
            planMode: _planMode,
            autoApply: _autoApply,
            onPlanMode: (String m) {
              setState(() {
                _planMode = m != 'off';
                _autoApply = m == 'auto';
              });
              if (m != 'off') {
                _dockTab = 'plan';
                _showRight = true;
                setState(() {});
              }
            },
            onOpenFiles: () => _openDock('files'),
            onOpenModels: () => _openSettings(tab: 'models'),
            onPickImage: _pickImage,
          ),
      ],
    );
  }

  Widget _centerHeader() {
    return SizedBox(
      height: 48,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12),
        child: Row(
          children: <Widget>[
            if (_collapsed)
              _headerButton(Icons.view_sidebar_outlined, '展开侧栏',
                  () => setState(() => _collapsed = false)),
            const SizedBox(width: 4),
            Expanded(
              child: Text(
                _conversationTitle,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 13.5, color: AppColors.ink3),
              ),
            ),
            _headerButton(Icons.edit_outlined, '新会话', () {
              _s.clearConversation();
              _requirement.clear();
              setState(() {});
            }),
            _headerButton(
              Icons.folder_outlined,
              '文件',
              () => _openDock('files'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _headerButton(IconData icon, String tooltip, VoidCallback onTap) {
    return Tooltip(
      message: tooltip,
      child: InkWell(
        borderRadius: BorderRadius.circular(8),
        hoverColor: AppColors.bgHover,
        onTap: onTap,
        child: SizedBox(
          width: 32,
          height: 32,
          child: Icon(icon, size: 17, color: AppColors.ink2),
        ),
      ),
    );
  }

  Widget _hero() {
    final Project? active = _s.projects.active;
    final String wsLabel = active == null
        ? (_s.isRemote ? _s.remoteUrl : '未打开项目')
        : active.rootPath;
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 20),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 760),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: <Widget>[
                  const BrandTile(size: 30),
                  const SizedBox(width: 10),
                  const Text(
                    '把需求交给 Agent',
                    style: TextStyle(
                      fontSize: 26,
                      height: 32 / 26,
                      fontWeight: FontWeight.w500,
                      color: AppColors.ink,
                      letterSpacing: -0.2,
                    ),
                  ),
                  const SizedBox(width: 7),
                  Container(
                    margin: const EdgeInsets.only(top: 2),
                    padding:
                        const EdgeInsets.symmetric(horizontal: 7, vertical: 1),
                    decoration: BoxDecoration(
                      color: AppColors.sidebar,
                      borderRadius: BorderRadius.circular(999),
                      border:
                          Border.all(color: AppColors.lineStrong, width: 0.6),
                    ),
                    child: const Text(
                      'ForgeAI',
                      style: TextStyle(
                        fontSize: 11,
                        fontFamily: 'monospace',
                        color: AppColors.ink3,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Align(
                alignment: Alignment.centerLeft,
                child: Padding(
                  padding: const EdgeInsets.only(left: 4),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(8),
                    hoverColor: AppColors.bgHover,
                    onTap: () => _openDock('files'),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 8, vertical: 4),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          const Icon(Icons.folder_open_outlined,
                              size: 15, color: AppColors.ink2),
                          const SizedBox(width: 5),
                          ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 480),
                            child: Text(
                              wsLabel,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                  fontSize: 13, color: AppColors.ink3),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 6),
              Composer(
                state: _s,
                controller: _requirement,
                onSubmit: _submit,
                planMode: _planMode,
                autoApply: _autoApply,
                hero: true,
                onPlanMode: (String m) {
                  setState(() {
                    _planMode = m != 'off';
                    _autoApply = m == 'auto';
                  });
                  if (m != 'off') _openDock('plan');
                },
                onOpenFiles: () => _openDock('files'),
                onOpenModels: () => _openSettings(tab: 'models'),
                onPickImage: _pickImage,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _rightPanel() {
    final double w = MediaQuery.of(context).size.width;
    final double width = (w * 0.42).clamp(380.0, 520.0);
    return Positioned(
      top: 0,
      right: 0,
      bottom: 0,
      width: width,
      child: Material(
        color: Colors.white,
        elevation: 0,
        child: Container(
          decoration: const BoxDecoration(
            border: Border(left: BorderSide(color: AppColors.line, width: 0.6)),
            boxShadow: <BoxShadow>[
              BoxShadow(
                  color: Color(0x14000000),
                  blurRadius: 24,
                  offset: Offset(-6, 0)),
            ],
          ),
          child: Column(
            children: <Widget>[
              _dockHeader(),
              if (_dockTab == 'plan' || _dockTab == 'changes')
                Padding(
                  padding: const EdgeInsets.fromLTRB(10, 6, 10, 0),
                  child: Row(
                    children: <Widget>[
                      _tabButton('plan', '计划'),
                      _tabButton('changes', '改动'),
                    ],
                  ),
                ),
              Expanded(child: _dockBody()),
            ],
          ),
        ),
      ),
    );
  }

  Widget _tabButton(String id, String label) {
    final bool active = _dockTab == id;
    return Padding(
      padding: const EdgeInsets.only(right: 4),
      child: InkWell(
        borderRadius: BorderRadius.circular(8),
        onTap: () => setState(() => _dockTab = id),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
          decoration: BoxDecoration(
            color: active ? AppColors.bgActive : Colors.transparent,
            borderRadius: BorderRadius.circular(8),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: active ? FontWeight.w500 : FontWeight.w400,
              color: active ? AppColors.ink : AppColors.ink3,
            ),
          ),
        ),
      ),
    );
  }

  Widget _dockHeader() {
    const Map<String, String> titles = <String, String>{
      'files': '文件',
      'plan': '计划与改动',
      'changes': '计划与改动',
      'plugins': '插件',
      'models': '模型',
      'agents': '子 Agent',
    };
    return SizedBox(
      height: 48,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 0, 8, 0),
        child: Row(
          children: <Widget>[
            Text(
              titles[_dockTab] ?? '',
              style:
                  const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600),
            ),
            const Spacer(),
            _headerButton(Icons.close_rounded, '关闭面板', () {
              setState(() => _showRight = false);
            }),
          ],
        ),
      ),
    );
  }

  Widget _dockBody() {
    switch (_dockTab) {
      case 'plan':
        return PlanPanel(state: _s);
      case 'changes':
        return ChangesPanel(state: _s, onOpenFile: _openFileFromChat);
      case 'plugins':
        return PluginsPanel(state: _s);
      case 'models':
        return ModelsPanel(state: _s);
      case 'agents':
        return AgentsPanel(state: _s);
      case 'files':
      default:
        return FilePanel(
          state: _s,
          initialPath: _pendingOpenFile,
          onPathConsumed: () {
            if (_pendingOpenFile != null) {
              setState(() => _pendingOpenFile = null);
            }
          },
        );
    }
  }

  Widget _splash() {
    return const Scaffold(
      backgroundColor: AppColors.bg,
      body: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            SizedBox(
              width: 24,
              height: 24,
              child: CircularProgressIndicator(
                strokeWidth: 2.2,
                color: AppColors.ink3,
              ),
            ),
            SizedBox(height: 14),
            Text('正在加载 ForgeAI…',
                style: TextStyle(fontSize: 12.5, color: AppColors.ink3)),
          ],
        ),
      ),
    );
  }

  Widget _error(String message) {
    return Scaffold(
      backgroundColor: AppColors.bg,
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              const Icon(Icons.error_outline_rounded,
                  size: 34, color: AppColors.err),
              const SizedBox(height: 12),
              const Text('初始化失败',
                  style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
              const SizedBox(height: 6),
              SelectableText(
                message,
                textAlign: TextAlign.center,
                style: const TextStyle(fontSize: 12, color: AppColors.ink3),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
