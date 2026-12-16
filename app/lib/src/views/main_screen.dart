import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:forgeai_core/forgeai_core.dart';
import '../state/app_state.dart';
import '../state/update_service.dart';
import '../theme.dart';
import 'panels/agents_panel.dart';
import 'panels/changes_panel.dart';
import 'panels/conversation_panel.dart';
import 'panels/file_panel.dart';
import 'panels/models_panel.dart';
import 'panels/plan_panel.dart';
import 'panels/plugins_panel.dart';
import 'panels/task_panel.dart';
import 'settings_dialog.dart';
import 'widgets/composer.dart';
import 'widgets/sidebar.dart';
import 'widgets/status_bar.dart';
import 'widgets/top_bar.dart';

/// 主界面：三栏工作台（浅色）。
/// 侧栏（导航/工作区） + 中栏（顶栏 / 会话 / 任务条 / 输入区） + 右侧 Dock
/// （文件 / 计划 / 改动 / 插件 / 模型 / Agent），底部状态栏。
class MainScreen extends StatefulWidget {
  final AppState state;
  const MainScreen({super.key, required this.state});

  @override
  State<MainScreen> createState() => _MainScreenState();
}

class _MainScreenState extends State<MainScreen> {
  final TextEditingController _requirement = TextEditingController();
  bool _showRight = true;
  bool _collapsed = false;
  bool _planMode = false;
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
      // 启动检查失败静默处理，不影响正常使用。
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
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: const Row(
          children: <Widget>[
            Icon(Icons.system_update_alt, color: AppColors.accent, size: 20),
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
                style: const TextStyle(fontSize: 13, color: AppColors.ink2, height: 1.6),
              ),
              const SizedBox(height: 8),
              const Text(
                '更新只替换程序文件，~/ForgeAI 下的工作区与会话数据不会丢失。',
                style: TextStyle(fontSize: 12, color: AppColors.ink3, height: 1.6),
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
    final ValueNotifier<String> progress =
        ValueNotifier<String>('正在下载 $tag …');
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (BuildContext ctx) => AlertDialog(
        backgroundColor: Colors.white,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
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
                  const LinearProgressIndicator(minHeight: 4),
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

  /// 危险操作确认弹窗（覆盖 / 删除文件）。
  Future<bool> _confirmDialog(String path, String op, String detail) async {
    if (!mounted) return false;
    final bool? ok = await showDialog<bool>(
      context: context,
      builder: (BuildContext ctx) => AlertDialog(
        backgroundColor: Colors.white,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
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
                  borderRadius: BorderRadius.circular(9),
                  border: Border.all(color: const Color(0xFFF5E2C4)),
                ),
                child: Text(
                  detail,
                  style: const TextStyle(
                      fontSize: 12.5, color: Color(0xFF7C4A08)),
                ),
              ),
              const SizedBox(height: 8),
              Text(
                '操作：$op · 路径：$path',
                style: const TextStyle(
                  fontSize: 11.5,
                  color: AppColors.ink3,
                  fontFamily: 'monospace',
                ),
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
    if (text.isEmpty || _s.busy) return;
    _requirement.clear();
    _s.submitRequirement(text, planMode: _planMode);
  }

  void _openDock(String tab) {
    setState(() {
      _dockTab = tab;
      _showRight = true;
    });
  }

  void _openFileFromChat(String path) {
    setState(() {
      _pendingOpenFile = path;
      _dockTab = 'files';
      _showRight = true;
    });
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
          body: Column(
            children: <Widget>[
              Expanded(
                child: Row(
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
                      },
                      onOpenSettings: () => showDialog<void>(
                        context: context,
                        builder: (_) => SettingsDialog(state: _s),
                      ),
                    ),
                    Expanded(child: _centerColumn()),
                    if (_showRight) ...<Widget>[
                      const VerticalDivider(
                          width: 1, thickness: 1, color: AppColors.line),
                      SizedBox(width: 420, child: _dock()),
                    ],
                  ],
                ),
              ),
              StatusBar(state: _s),
            ],
          ),
        );
      },
    );
  }

  Widget _centerColumn() {
    final List<Task> tasks = _s.tasks;
    return Column(
      children: <Widget>[
        TopBar(
          state: _s,
          onRefresh: () => setState(() {}),
        ),
        Expanded(
          child: ChatView(
            state: _s,
            onOpenFile: _openFileFromChat,
            onUseSuggestion: (String text) {
              _requirement.text = text;
              _requirement.selection =
                  TextSelection.collapsed(offset: text.length);
              setState(() {});
            },
          ),
        ),
        if (tasks.isNotEmpty)
          Container(
            height: 140,
            decoration: const BoxDecoration(
              color: AppColors.bgSubtle,
              border: Border(top: BorderSide(color: AppColors.line)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 7, 14, 3),
                  child: Row(
                    children: <Widget>[
                      const Icon(Icons.layers_outlined,
                          size: 13, color: AppColors.ink4),
                      const SizedBox(width: 6),
                      const Text(
                        '后台任务',
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                          color: AppColors.ink4,
                          letterSpacing: 0.4,
                        ),
                      ),
                      const Spacer(),
                      Text(
                        '${tasks.length}',
                        style: const TextStyle(
                            fontSize: 11, color: AppColors.ink4),
                      ),
                    ],
                  ),
                ),
                Expanded(child: TaskPanel(state: _s)),
              ],
            ),
          ),
        Composer(
          state: _s,
          controller: _requirement,
          onSubmit: _submit,
          planMode: _planMode,
          onTogglePlan: (bool v) {
            setState(() => _planMode = v);
            if (v) _openDock('plan');
          },
        ),
      ],
    );
  }

  Widget _dock() {
    const List<Map<String, String>> tabs = <Map<String, String>>[
      <String, String>{'id': 'files', 'label': '文件'},
      <String, String>{'id': 'plan', 'label': '计划'},
      <String, String>{'id': 'changes', 'label': '改动'},
      <String, String>{'id': 'plugins', 'label': '插件'},
      <String, String>{'id': 'models', 'label': '模型'},
      <String, String>{'id': 'agents', 'label': 'Agent'},
    ];

    return Container(
      color: Colors.white,
      child: Column(
        children: <Widget>[
          Container(
            height: 52,
            padding: const EdgeInsets.symmetric(horizontal: 8),
            decoration: const BoxDecoration(
              color: AppColors.sidebar,
              border: Border(bottom: BorderSide(color: AppColors.line)),
            ),
            child: Row(
              children: <Widget>[
                Expanded(
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: tabs.map((Map<String, String> t) {
                        final bool active = _dockTab == t['id'];
                        return Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 2),
                          child: Material(
                            color: active ? Colors.white : Colors.transparent,
                            borderRadius: BorderRadius.circular(8),
                            child: InkWell(
                              borderRadius: BorderRadius.circular(8),
                              onTap: () => setState(() => _dockTab = t['id']!),
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 10, vertical: 7),
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(8),
                                  border: Border.all(
                                    color: active
                                        ? AppColors.line
                                        : Colors.transparent,
                                  ),
                                ),
                                child: Text(
                                  t['label']!,
                                  style: TextStyle(
                                    fontSize: 12.5,
                                    fontWeight: active
                                        ? FontWeight.w600
                                        : FontWeight.w400,
                                    color: active
                                        ? AppColors.ink
                                        : AppColors.ink3,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        );
                      }).toList(growable: false),
                    ),
                  ),
                ),
                IconButton(
                  onPressed: () => setState(() => _showRight = false),
                  tooltip: '收起面板',
                  icon: const Icon(Icons.close_rounded,
                      size: 17, color: AppColors.ink3),
                  splashRadius: 16,
                  constraints:
                      const BoxConstraints.tightFor(width: 30, height: 30),
                  padding: EdgeInsets.zero,
                ),
              ],
            ),
          ),
          Expanded(child: _dockBody()),
        ],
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
              width: 28,
              height: 28,
              child: CircularProgressIndicator(
                strokeWidth: 2.6,
                color: AppColors.accent,
              ),
            ),
            SizedBox(height: 16),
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
                  size: 36, color: AppColors.err),
              const SizedBox(height: 12),
              const Text('初始化失败',
                  style: TextStyle(
                      fontSize: 15, fontWeight: FontWeight.w600)),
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