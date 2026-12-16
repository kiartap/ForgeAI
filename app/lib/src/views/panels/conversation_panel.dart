import 'package:material_ui/material_ui.dart';
import '../../state/app_state.dart';
import '../../theme.dart';
import '../../widgets/brand.dart';
import '../../widgets/markdown_view.dart';

/// 会话消息区（DSH Conversation 样式）：居中对话流，用户消息右对齐浅灰气泡，
/// 助手消息无气泡、左对齐 Markdown。
class ChatView extends StatefulWidget {
  final AppState state;
  final ValueChanged<String> onOpenFile;
  final ValueChanged<String>? onUseSuggestion;

  const ChatView({
    super.key,
    required this.state,
    required this.onOpenFile,
    this.onUseSuggestion,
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
    if (turns.length != _lastCount) {
      _lastCount = turns.length;
      _scrollToBottom();
    }
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints c) {
        final double side = c.maxWidth > 900 ? 24 : 14;
        return ListView.builder(
          controller: _scroll,
          padding: EdgeInsets.fromLTRB(side, 18, side, 18),
          itemCount: turns.length,
          itemBuilder: (BuildContext context, int i) {
            return Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 760),
                child: _TurnBubble(
                  turn: turns[i],
                  onOpenFile: widget.onOpenFile,
                ),
              ),
            );
          },
        );
      },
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
    if (isUser) {
      return Padding(
        padding: const EdgeInsets.only(bottom: 22),
        child: Align(
          alignment: Alignment.centerRight,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
              decoration: BoxDecoration(
                color: AppColors.sidebar,
                borderRadius: const BorderRadius.only(
                  topLeft: Radius.circular(18),
                  topRight: Radius.circular(18),
                  bottomLeft: Radius.circular(18),
                  bottomRight: Radius.circular(4),
                ),
                border: Border.all(color: AppColors.lineStrong, width: 0.6),
              ),
              child: SelectableText(
                turn.text.isEmpty ? '…' : turn.text,
                style: const TextStyle(
                    fontSize: 14, height: 1.6, color: AppColors.ink),
              ),
            ),
          ),
        ),
      );
    }
    final Color textColor =
        turn.error ? AppColors.err : (isSystem ? AppColors.warn : AppColors.ink);
    return Padding(
      padding: const EdgeInsets.only(bottom: 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              if (isSystem)
                const Icon(Icons.error_outline, size: 14, color: AppColors.warn)
              else
                const BrandTile(size: 16),
              const SizedBox(width: 6),
              Text(
                isSystem
                    ? (turn.title.isEmpty ? '系统' : turn.title)
                    : (turn.title.isEmpty ? 'ForgeAI' : turn.title),
                style: const TextStyle(fontSize: 12, color: AppColors.ink4),
              ),
            ],
          ),
          const SizedBox(height: 7),
          MarkdownView(
            text: turn.text.isEmpty ? '…' : turn.text,
            color: textColor,
            fontSize: 14,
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
    );
  }
}

class _FileChip extends StatelessWidget {
  final String path;
  final VoidCallback onTap;
  const _FileChip({required this.path, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return Material(
      color: AppColors.sidebar,
      borderRadius: BorderRadius.circular(8),
      child: InkWell(
        borderRadius: BorderRadius.circular(8),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: AppColors.lineStrong, width: 0.6),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              const Icon(Icons.insert_drive_file_outlined,
                  size: 12, color: AppColors.ink3),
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
