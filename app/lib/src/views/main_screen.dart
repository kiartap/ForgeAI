import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../state/app_state.dart';
import 'panels/conversation_panel.dart';
import 'panels/task_panel.dart';
import 'panels/file_panel.dart';
import 'panels/terminal_panel.dart';
import 'widgets/command_bar.dart';

/// Main screen: DeepSeek Harness inspired layout.
///
/// Desktop: three-column (tasks | conversation | files+terminal).
/// Mobile: bottom navigation switches between the four panels.
class MainScreen extends StatelessWidget {
  const MainScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    state.init();

    return LayoutBuilder(
      builder: (context, constraints) {
        final wide = constraints.maxWidth > 900;
        if (wide) {
          return Scaffold(
            body: Column(
              children: [
                const CommandBar(),
                Expanded(
                  child: Row(
                    children: [
                      SizedBox(width: 280, child: TaskPanel()),
                      const VerticalDivider(width: 1),
                      Expanded(child: ConversationPanel()),
                      const VerticalDivider(width: 1),
                      SizedBox(
                        width: 420,
                        child: Column(
                          children: [
                            Expanded(child: FilePanel()),
                            const Divider(height: 1),
                            SizedBox(height: 220, child: TerminalPanel()),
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
        return Scaffold(
          body: Column(
            children: [
              const CommandBar(),
              Expanded(
                child: TabBarView(
                  children: const [
                    ConversationPanel(),
                    TaskPanel(),
                    FilePanel(),
                    TerminalPanel(),
                  ],
                ),
              ),
            ],
          ),
          bottomNavigationBar: const _MobileTabs(),
        );
      },
    );
  }
}

class _MobileTabs extends StatelessWidget {
  const _MobileTabs();

  @override
  Widget build(BuildContext context) {
    return NavigationBar(
      selectedIndex: 0,
      destinations: const [
        NavigationDestination(icon: Icon(Icons.chat), label: '对话'),
        NavigationDestination(icon: Icon(Icons.checklist), label: '任务'),
        NavigationDestination(icon: Icon(Icons.folder), label: '文件'),
        NavigationDestination(icon: Icon(Icons.terminal), label: '终端'),
      ],
    );
  }
}