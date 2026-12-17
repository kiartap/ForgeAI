import 'dart:io';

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

  /// 本轮执行详情的快照：跑完之后仍留在对话末尾，便于回看思考与工具调用。
  List<Map<String, dynamic>>? _lastActs;

  @override
  Widget build(BuildContext context) {
    final List<ChatTurn> turns = widget.state.turns;
    if (widget.state.busy && widget.state.taskActivities.isNotEmpty) {
      _lastActs = widget.state.taskActivities;
    } else if (turns.isEmpty) {
      _lastActs = null;
    }
    final List<Map<String, dynamic>> acts =
        _lastActs ?? const <Map<String, dynamic>>[];
    final int extra = acts.isNotEmpty ? 1 : 0;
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
          itemCount: turns.length + extra,
          itemBuilder: (BuildContext context, int i) {
            if (i >= turns.length) {
              return Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 760),
                  child: Padding(
                    padding: const EdgeInsets.only(bottom: 20),
                    child: _TaskActivitiesPanel(activities: acts),
                  ),
                ),
              );
            }
            return Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 760),
                child: _TurnBubble(
                  turn: turns[i],
                  onOpenFile: widget.onOpenFile,
                  rootPath: widget.state.workspace?.project.rootPath,
                ),
              ),
            );
          },
        );
      },
    );
  }
}

/// 子 Agent 实时执行详情：思考过程、工具调用参数、命令与执行结果。
class _TaskActivitiesPanel extends StatelessWidget {
  final List<Map<String, dynamic>> activities;
  const _TaskActivitiesPanel({required this.activities});

  @override
  Widget build(BuildContext context) {
    final Map<String, List<Map<String, dynamic>>> groups =
        <String, List<Map<String, dynamic>>>{};
    for (final Map<String, dynamic> a in activities) {
      final String key =
          (a['agent_id'] ?? a['task_id'] ?? 'forgeai').toString();
      groups.putIfAbsent(key, () => <Map<String, dynamic>>[]).add(a);
    }
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      decoration: BoxDecoration(
        color: AppColors.bgSubtle,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppColors.line, width: 0.6),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              const Icon(Icons.hub_outlined, size: 15, color: AppColors.ink3),
              const SizedBox(width: 6),
              Text(
                '子 Agent 执行详情（思考 / 指令 / 命令，${activities.length} 条）',
                style: const TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: AppColors.ink2,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          ...groups.entries
              .map((MapEntry<String, List<Map<String, dynamic>>> e) {
            final List<Map<String, dynamic>> list = e.value.length > 50
                ? e.value.sublist(e.value.length - 50)
                : e.value;
            return Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    e.key,
                    style: const TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                      color: AppColors.ink2,
                    ),
                  ),
                  const SizedBox(height: 4),
                  ...list.map(_row),
                ],
              ),
            );
          }),
        ],
      ),
    );
  }

  Widget _row(Map<String, dynamic> a) {
    final String kind = (a['kind'] ?? '').toString();
    String tag = '';
    String body = '';
    String tool = '';
    Color tagBg = AppColors.bgActive;
    Color tagFg = AppColors.ink2;
    Color bodyColor = AppColors.ink3;
    if (kind == 'thinking') {
      tag = '思考';
      body = (a['text'] ?? '').toString();
    } else if (kind == 'reasoning') {
      tag = '思考过程';
      tagBg = const Color(0xFFF1F0EF);
      tagFg = const Color(0xFF6B5B45);
      body = (a['text'] ?? '').toString();
      bodyColor = AppColors.ink;
    } else if (kind == 'message') {
      tag = '输出';
      body = (a['text'] ?? '').toString();
    } else if (kind == 'tool_call') {
      tag = '调用指令';
      tagBg = const Color(0xFFEEF3FB);
      tagFg = const Color(0xFF3B5B8C);
      tool = (a['tool'] ?? '').toString();
      body = (a['args'] ?? '{}').toString();
    } else if (kind == 'tool_result') {
      final bool ok = a['ok'] != false;
      tag = ok ? '执行结果' : '执行失败';
      if (!ok) {
        tagBg = const Color(0xFFFDECEA);
        tagFg = AppColors.err;
        bodyColor = AppColors.err;
      }
      tool = (a['tool'] ?? '').toString();
      body = (a['text'] ?? '').toString();
    } else {
      return const SizedBox.shrink();
    }
    // 正在流式输出：行尾带光标，能看出「还在写」而不是卡住了。
    if (a['streaming'] == true && body.isNotEmpty) body = '$body ▍';
    return Padding(
      padding: const EdgeInsets.only(bottom: 5),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                decoration: BoxDecoration(
                  color: tagBg,
                  borderRadius: BorderRadius.circular(4),
                ),
                child: Text(
                  tag,
                  style: TextStyle(fontSize: 10.5, color: tagFg),
                ),
              ),
              const SizedBox(width: 5),
              if (tool.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: Text(
                    tool,
                    style: const TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                      color: AppColors.ink2,
                    ),
                  ),
                ),
              if (kind == 'thinking' || kind == 'message')
                Expanded(
                  child: SelectableText(
                    body,
                    style: TextStyle(
                        fontSize: 11.5, color: bodyColor, height: 1.5),
                  ),
                ),
            ],
          ),
          if (kind != 'thinking' && kind != 'message' && body.trim().isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(left: 2, top: 2),
              child: SelectableText(
                body,
                style: TextStyle(
                  fontSize: 11,
                  height: 1.5,
                  fontFamily: 'monospace',
                  color: bodyColor,
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _TurnBubble extends StatelessWidget {
  final ChatTurn turn;
  final ValueChanged<String> onOpenFile;
  final String? rootPath;

  const _TurnBubble(
      {required this.turn, required this.onOpenFile, this.rootPath});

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
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  SelectableText(
                    turn.text.isEmpty ? '…' : turn.text,
                    style: const TextStyle(
                        fontSize: 14, height: 1.6, color: AppColors.ink),
                  ),
                  if (turn.attachments.isNotEmpty && rootPath != null)
                    _UserImageStrip(
                      root: rootPath!,
                      paths: turn.attachments,
                    ),
                ],
              ),
            ),
          ),
        ),
      );
    }
    final Color textColor = turn.error
        ? AppColors.err
        : (isSystem ? AppColors.warn : AppColors.ink);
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
            rootPath: rootPath,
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
                          onPreview: _isHtml(f) && rootPath != null
                              ? () => _openHtml(rootPath!, f)
                              : null,
                        ))
                    .toList(growable: false),
              ),
            ),
        ],
      ),
    );
  }
}

/// 用户消息里的图片缩略图：点开看大图（网页端是灯箱，桌面端是弹层）。
class _UserImageStrip extends StatelessWidget {
  final String root;
  final List<String> paths;
  const _UserImageStrip({required this.root, required this.paths});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Wrap(
        spacing: 6,
        runSpacing: 6,
        alignment: WrapAlignment.end,
        children: paths.map((String rel) {
          return GestureDetector(
            onTap: () => _openImage(context, '$root/$rel'),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: Image.file(
                File('$root/$rel'),
                width: 132,
                height: 132,
                fit: BoxFit.cover,
                errorBuilder: (_, __, ___) => Container(
                  width: 132,
                  height: 44,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: AppColors.bgMuted,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(rel.split(RegExp(r'[/\\]')).last,
                      style: const TextStyle(
                          fontSize: 10.5,
                          fontFamily: 'monospace',
                          color: AppColors.ink3)),
                ),
              ),
            ),
          );
        }).toList(growable: false),
      ),
    );
  }

  void _openImage(BuildContext context, String abs) {
    showDialog<void>(
      context: context,
      builder: (BuildContext c) => Dialog(
        backgroundColor: Colors.transparent,
        insetPadding: const EdgeInsets.all(28),
        child: GestureDetector(
          onTap: () => Navigator.of(c).pop(),
          child: InteractiveViewer(
            maxScale: 4,
            child: Image.file(File(abs), fit: BoxFit.contain),
          ),
        ),
      ),
    );
  }
}

/// 是否是可以在浏览器里看的页面。
bool _isHtml(String path) {
  final String p = path.toLowerCase().split('?').first;
  return p.endsWith('.html') || p.endsWith('.htm');
}

/// 桌面端没有内嵌浏览器内核：用系统默认浏览器打开（网页端则是内嵌预览）。
Future<void> _openHtml(String root, String rel) async {
  final String abs = '$root/$rel';
  try {
    if (Platform.isMacOS) {
      await Process.start('open', <String>[abs]);
    } else if (Platform.isWindows) {
      await Process.start('cmd', <String>['/c', 'start', '', abs]);
    } else {
      await Process.start('xdg-open', <String>[abs]);
    }
  } catch (_) {
    // 打不开就算了，不打断对话。
  }
}

class _FileChip extends StatelessWidget {
  final String path;
  final VoidCallback onTap;
  final VoidCallback? onPreview;
  const _FileChip({required this.path, required this.onTap, this.onPreview});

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
              if (onPreview != null) ...<Widget>[
                const SizedBox(width: 6),
                GestureDetector(
                  onTap: onPreview,
                  child: const Text('预览',
                      style: TextStyle(fontSize: 11, color: AppColors.ink3)),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
