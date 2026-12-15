import 'package:material_ui/material_ui.dart';
import '../state/app_state.dart';
import 'panels/conversation_panel.dart';
import 'panels/task_panel.dart';
import 'panels/file_panel.dart';
import 'panels/terminal_panel.dart';
import 'widgets/command_bar.dart';
import 'settings_dialog.dart';

/// 主界面：参考 deepseek-harness 的三栏 AppFrame。
/// 左栏（导航/会话列表） + 中栏（会话对话 + composer + 后台任务分栏） + 右侧 dock（文件/计划/改动/插件/模型）。
/// 中栏优先保留空间；右侧面板可收起。
class MainScreen extends StatefulWidget {
  final AppState state;
  const MainScreen({super.key, required this.state});

  @override
  State<MainScreen> createState() => _MainScreenState();
}

class _MainScreenState extends State<MainScreen> {
  final TextEditingController _requirement = TextEditingController();
  bool _showRight = true;
  String _dockTab = 'files';

  @override
  void initState() {
    super.initState();
    widget.state.bootstrapAgents();
  }

  void _submit() {
    final text = _requirement.text.trim();
    if (text.isEmpty) return;
    _requirement.clear();
    widget.state.submitRequirement(text);
  }

  void _openDock(String tab) => setState(() {
        _dockTab = tab;
        _showRight = true;
      });

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Column(
        children: [
          CommandBar(
            state: widget.state,
            onOpenSettings: () => showDialog(
              context: context,
              builder: (_) => SettingsDialog(state: widget.state),
            ),
          ),
          Expanded(
            child: Row(
              children: [
                // ── 左栏：导航（264~420px，默认 280）──
                SizedBox(
                  width: 280,
                  child: Container(
                    color: const Color(0xFF181B21),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        const Padding(
                          padding: EdgeInsets.all(16),
                          child: Text('ForgeAI',
                              style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
                        ),
                        const Padding(
                          padding: EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                          child: Text('工作区',
                              style: TextStyle(fontSize: 11, color: Color(0xFF98A1B2))),
                        ),
                        ListTile(
                          dense: true,
                          leading: const Icon(Icons.folder),
                          title: const Text('当前项目'),
                          onTap: () => _openDock('files'),
                        ),
                        const Padding(
                          padding: EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                          child: Text('能力',
                              style: TextStyle(fontSize: 11, color: Color(0xFF98A1B2))),
                        ),
                        _nav(Icons.list_alt, '计划', 'plan'),
                        _nav(Icons.compare_arrows, '改动文件', 'changes'),
                        _nav(Icons.extension, '插件', 'plugins'),
                        _nav(Icons.smart_toy, 'Agent 分配', 'agents'),
                        const Spacer(),
                        ListTile(
                          dense: true,
                          leading: Icon(_showRight ? Icons.chevron_left : Icons.chevron_right),
                          title: Text(_showRight ? '收起侧栏' : '展开侧栏'),
                          onTap: () => setState(() => _showRight = !_showRight),
                        ),
                      ],
                    ),
                  ),
                ),
                const VerticalDivider(width: 1),

                // ── 中栏：会话（对话 + composer + 后台任务分栏）──
                Expanded(
                  child: Column(
                    children: [
                      Expanded(
                        child: ConversationPanel(
                          state: widget.state,
                          controller: _requirement,
                          onSubmit: _submit,
                        ),
                      ),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                        decoration: const BoxDecoration(
                          border: Border(top: BorderSide(color: Color(0xFF2B303A))),
                        ),
                        child: Row(
                          children: [
                            const Chip(label: Text('📋 计划模式')),
                            const SizedBox(width: 8),
                            Expanded(
                              child: TextField(
                                controller: _requirement,
                                decoration: const InputDecoration(
                                    hintText: '提出开发需求…', border: OutlineInputBorder()),
                                onSubmitted: (_) => _submit(),
                              ),
                            ),
                            const SizedBox(width: 8),
                            ElevatedButton(onPressed: _submit, child: const Text('发送')),
                          ],
                        ),
                      ),
                      // 后台任务分栏（会话面板活动）
                      SizedBox(
                        height: 150,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                              color: const Color(0xFF1F232B),
                              child: Row(
                                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                children: [
                                  const Text('▸ 后台任务',
                                      style: TextStyle(fontSize: 12, color: Color(0xFF98A1B2))),
                                  Text('${widget.state.tasks.length}',
                                      style: const TextStyle(fontSize: 12)),
                                ],
                              ),
                            ),
                            Expanded(child: TaskPanel(state: widget.state)),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),

                // ── 右栏 dock（贴边面板）──
                if (_showRight) ...[
                  const VerticalDivider(width: 1),
                  SizedBox(
                    width: 380,
                    child: Container(
                      color: const Color(0xFF181B21),
                      child: Column(
                        children: [
                          SingleChildScrollView(
                            scrollDirection: Axis.horizontal,
                            child: Row(
                              children: [
                                _tab('文件', 'files'),
                                _tab('计划', 'plan'),
                                _tab('改动', 'changes'),
                                _tab('插件', 'plugins'),
                                _tab('模型', 'models'),
                              ],
                            ),
                          ),
                          Expanded(child: _dockBody()),
                        ],
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _nav(IconData icon, String label, String tab) => ListTile(
        dense: true,
        leading: Icon(icon),
        title: Text(label),
        onTap: () => _openDock(tab),
      );

  Widget _tab(String label, String tab) => TextButton(
        onPressed: () => setState(() => _dockTab = tab),
        style: TextButton.styleFrom(
            foregroundColor: _dockTab == tab ? Colors.blue : const Color(0xFF98A1B2)),
        child: Text(label),
      );

  Widget _dockBody() {
    switch (_dockTab) {
      case 'plan':
        return const Padding(
          padding: EdgeInsets.all(12),
          child: Text('计划将在提交需求后显示在右侧，可审阅后批准。',
              style: TextStyle(color: Color(0xFF98A1B2))),
        );
      case 'changes':
      case 'plugins':
      case 'models':
      case 'agents':
        return Padding(
          padding: const EdgeInsets.all(12),
          child: Text('$_dockTab（请在设置页配置模型/Agent；改动与插件由核心库管理）。',
              style: const TextStyle(color: Color(0xFF98A1B2))),
        );
      case 'files':
      default:
        return Column(
          children: [
            Expanded(child: FilePanel(state: widget.state)),
            const Divider(height: 1),
            SizedBox(height: 160, child: TerminalPanel(state: widget.state)),
          ],
        );
    }
  }
}
