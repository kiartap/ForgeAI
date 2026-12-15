import 'package:material_ui/material_ui.dart';
import '../state/app_state.dart';
import 'panels/conversation_panel.dart';
import 'panels/task_panel.dart';
import 'panels/file_panel.dart';
import 'panels/terminal_panel.dart';
import 'widgets/command_bar.dart';
import 'settings_dialog.dart';

/// 主界面：参考 deepseek-harness 布局，突出任务区/对话区/文件区/执行过程。
class MainScreen extends StatefulWidget {
  final AppState state;
  const MainScreen({super.key, required this.state});

  @override
  State<MainScreen> createState() => _MainScreenState();
}

class _MainScreenState extends State<MainScreen> {
  final TextEditingController _requirement = TextEditingController();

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
                SizedBox(
                  width: 280,
                  child: Column(
                    children: [
                      const Padding(
                        padding: EdgeInsets.all(8),
                        child: Align(
                          alignment: Alignment.centerLeft,
                          child: Text('任务 / 计划',
                              style: TextStyle(fontWeight: FontWeight.bold)),
                        ),
                      ),
                      Expanded(child: TaskPanel(state: widget.state)),
                    ],
                  ),
                ),
                const VerticalDivider(width: 1),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.all(8),
                    child: ConversationPanel(
                      state: widget.state,
                      controller: _requirement,
                      onSubmit: _submit,
                    ),
                  ),
                ),
                const VerticalDivider(width: 1),
                SizedBox(
                  width: 300,
                  child: Column(
                    children: [
                      Expanded(child: FilePanel(state: widget.state)),
                      const Divider(height: 1),
                      Expanded(child: TerminalPanel(state: widget.state)),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
