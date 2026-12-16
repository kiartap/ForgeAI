import 'package:material_ui/material_ui.dart';
import '../../state/app_state.dart';
import '../../theme.dart';

/// 会话区：空状态 Hero + 消息气泡流。
class ChatView extends StatefulWidget {
  final AppState state;
  final ValueChanged<String> onOpenFile;
  final ValueChanged<String> onUseSuggestion;

  const ChatView({
    super.key,
    required this.state,
    required this.onOpenFile,
    required this.onUseSuggestion,
  });

  @override
  State<ChatView> createState() => _ChatViewState();
}

class _ChatViewState extends State<ChatView> {
  final ScrollController _scroll = ScrollController();
  int _lastCount = 0;

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_scroll.hasClients) return;
      _scroll.animateTo(
        _scroll.position.maxScrollExtent,
        duration: const Duration(milliseconds: 200),
        curve: Curves.easeOut,
      );
    });
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final List<ChatTurn> turns = widget.state.turns;
    if (turns.isEmpty) {
      return _HeroView(onUseSuggestion: widget.onUseSuggestion);
    }
    if (turns.length != _lastCount) {
      _lastCount = turns.length;
      _scrollToBottom();
    }
    return ListView.builder(
      controller: _scroll,
      padding: const EdgeInsets.fromLTRB(22, 22, 22, 8),
      itemCount: turns.length,
      itemBuilder: (BuildContext context, int i) {
        return _TurnBubble(
          turn: turns[i],
          onOpenFile: widget.onOpenFile,
        );
      },
    );
  }
}

class _HeroView extends StatelessWidget {
  final ValueChanged<String> onUseSuggestion;
  const _HeroView({required this.onUseSuggestion});

  @override
  Widget build(BuildContext context) {
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(28),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 720),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Container(
                width: 54,
                height: 54,
                decoration: BoxDecoration(
                  gradient: kBrandGradient,
                  borderRadius: BorderRadius.circular(16),
                  boxShadow: const <BoxShadow>[
                    BoxShadow(
                      color: Color(0x402F54EB),
                      blurRadius: 26,
                      offset: Offset(0, 12),
                    ),
                  ],
                ),
                child:
                    const Icon(Icons.auto_awesome, color: Colors.white, size: 26),
              ),
              const SizedBox(height: 18),
              const Text(
                '把需求交给 Agent',
                style: TextStyle(
                  fontSize: 25,
                  fontWeight: FontWeight.w700,
                  letterSpacing: -0.5,
                ),
              ),
              const SizedBox(height: 8),
              const Text(
                '主控 Agent 拆解任务、派发子 Agent 读写代码、执行命令并汇总结果',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 13.5, color: AppColors.ink3),
              ),
              const SizedBox(height: 26),
              LayoutBuilder(
                builder: (BuildContext context, BoxConstraints c) {
                  final bool narrow = c.maxWidth < 560;
                  final List<Widget> cards = <Widget>[
                    _SuggestionCard(
                      icon: Icons.search_rounded,
                      title: '快速理解项目',
                      desc: '让 search Agent 浏览目录并总结关键文件',
                      onTap: () => onUseSuggestion(
                          '阅读当前项目结构，总结每个文件的作用和入口。'),
                    ),
                    _SuggestionCard(
                      icon: Icons.science_outlined,
                      title: '运行与排错',
                      desc: '让 test / build Agent 执行命令并解读输出',
                      onTap: () => onUseSuggestion(
                          '运行项目的测试或构建命令，分析失败原因并给出修复建议。'),
                    ),
                    _SuggestionCard(
                      icon: Icons.edit_outlined,
                      title: '编写代码',
                      desc: '让 code Agent 修改文件，自动快照可回退',
                      onTap: () => onUseSuggestion(
                          '为当前项目实现一个新功能，并写入代码文件。'),
                    ),
                  ];
                  if (narrow) {
                    return Column(
                      children: cards
                          .map((Widget c) => Padding(
                                padding: const EdgeInsets.only(bottom: 10),
                                child: c,
                              ))
                          .toList(growable: false),
                    );
                  }
                  return Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: cards
                        .map((Widget c) => Expanded(
                              child: Padding(
                                padding:
                                    const EdgeInsets.symmetric(horizontal: 5),
                                child: c,
                              ),
                            ))
                        .toList(growable: false),
                  );
                },
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SuggestionCard extends StatelessWidget {
  final IconData icon;
  final String title;
  final String desc;
  final VoidCallback onTap;

  const _SuggestionCard({
    required this.icon,
    required this.title,
    required this.desc,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.white,
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        hoverColor: AppColors.bgSubtle,
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: AppColors.line),
            boxShadow: const <BoxShadow>[
              BoxShadow(
                color: Color(0x0D101828),
                blurRadius: 3,
                offset: Offset(0, 1),
              ),
            ],
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Row(
                children: <Widget>[
                  Icon(icon, size: 16, color: AppColors.accent),
                  const SizedBox(width: 7),
                  Expanded(
                    child: Text(
                      title,
                      style: const TextStyle(
                        fontWeight: FontWeight.w600,
                        fontSize: 12.5,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 5),
              Text(
                desc,
                style: const TextStyle(fontSize: 11.5, color: AppColors.ink3),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _TurnBubble extends StatelessWidget {
  final ChatTurn turn;
  final ValueChanged<String> onOpenFile;

  const _TurnBubble({required this.turn, required this.onOpenFile});

  @override
  Widget build(BuildContext context) {
    final bool isUser = turn.role == 'user';
    final bool isSystem = turn.role == 'system';
    final CrossAxisAlignment cross =
        isUser ? CrossAxisAlignment.end : CrossAxisAlignment.start;

    final Widget avatar = Container(
      width: 30,
      height: 30,
      decoration: BoxDecoration(
        gradient: turn.role == 'ai' ? kBrandGradient : null,
        color: turn.role == 'ai'
            ? null
            : isSystem
                ? AppColors.warnSoft
                : AppColors.bgMuted,
        borderRadius: BorderRadius.circular(9),
        border: turn.role == 'ai'
            ? null
            : Border.all(
                color:
                    isSystem ? const Color(0xFFF5E2C4) : AppColors.line),
      ),
      alignment: Alignment.center,
      child: turn.role == 'ai'
          ? const Icon(Icons.auto_awesome, size: 14, color: Colors.white)
          : Text(
              isUser ? '我' : '!',
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w700,
                color: isSystem ? AppColors.warn : AppColors.ink2,
              ),
            ),
    );

    final Color bubbleBg = isUser
        ? AppColors.accent
        : turn.error
            ? AppColors.errSoft
            : isSystem
                ? AppColors.warnSoft
                : Colors.white;
    final Color bubbleBorder = isUser
        ? AppColors.accent
        : turn.error
            ? const Color(0xFFF6CACA)
            : isSystem
                ? const Color(0xFFF5E2C4)
                : AppColors.line;
    final Color textColor = isUser
        ? Colors.white
        : turn.error
            ? const Color(0xFF991B1B)
            : isSystem
                ? const Color(0xFF7C4A08)
                : AppColors.ink;

    return Padding(
      padding: const EdgeInsets.only(bottom: 20),
      child: Row(
        mainAxisAlignment:
            isUser ? MainAxisAlignment.end : MainAxisAlignment.start,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          if (!isUser) ...<Widget>[avatar, const SizedBox(width: 12)],
          Flexible(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 700),
              child: Column(
                crossAxisAlignment: cross,
                children: <Widget>[
                  Padding(
                    padding:
                        const EdgeInsets.only(bottom: 5, left: 2, right: 2),
                    child: Text(
                      '${isUser ? '你' : (turn.title.isEmpty ? 'ForgeAI' : turn.title)} · ${_fmtTime(turn.time)}',
                      style: const TextStyle(
                          fontSize: 11, color: AppColors.ink4),
                    ),
                  ),
                  Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 14, vertical: 11),
                    decoration: BoxDecoration(
                      color: bubbleBg,
                      borderRadius: BorderRadius.only(
                        topLeft: Radius.circular(isUser ? 13 : 5),
                        topRight: Radius.circular(isUser ? 5 : 13),
                        bottomLeft: const Radius.circular(13),
                        bottomRight: const Radius.circular(13),
                      ),
                      border: Border.all(color: bubbleBorder),
                      boxShadow: isUser
                          ? null
                          : const <BoxShadow>[
                              BoxShadow(
                                color: Color(0x0D101828),
                                blurRadius: 2,
                                offset: Offset(0, 1),
                              ),
                            ],
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        SelectableText(
                          turn.text.isEmpty ? '…' : turn.text,
                          style: TextStyle(
                            fontSize: 13.5,
                            height: 1.65,
                            color: textColor,
                          ),
                        ),
                        if (turn.files.isNotEmpty)
                          Padding(
                            padding: const EdgeInsets.only(top: 8),
                            child: Wrap(
                              spacing: 6,
                              runSpacing: 6,
                              children: turn.files
                                  .map((String f) => _FileChip(
                                        path: f,
                                        onTap: () => onOpenFile(f),
                                      ))
                                  .toList(growable: false),
                            ),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
          if (isUser) ...<Widget>[const SizedBox(width: 12), avatar],
        ],
      ),
    );
  }

  static String _fmtTime(DateTime t) =>
      '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';
}

class _FileChip extends StatelessWidget {
  final String path;
  final VoidCallback onTap;
  const _FileChip({required this.path, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return Material(
      color: AppColors.bgMuted,
      borderRadius: BorderRadius.circular(8),
      child: InkWell(
        borderRadius: BorderRadius.circular(8),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: AppColors.line),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              const Icon(Icons.description_outlined,
                  size: 13, color: AppColors.ink3),
              const SizedBox(width: 5),
              Text(
                path,
                style: const TextStyle(
                  fontFamily: 'monospace',
                  fontSize: 11.5,
                  color: AppColors.ink2,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}