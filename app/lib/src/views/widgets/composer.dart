import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:forgeai_core/forgeai_core.dart' as core;
import 'package:forgeai_core/forgeai_core.dart' show AgentToolRegistry;
import '../../state/app_state.dart';
import '../../theme.dart';

/// DSH 风格输入卡片：28px 大圆角、发丝边框、轻阴影；
/// 顶部多行输入，底部 + / 计划 / 模型 / 圆形发送按钮。
class Composer extends StatefulWidget {
  final AppState state;
  final TextEditingController controller;
  final VoidCallback onSubmit;
  final ValueChanged<String> onPlanMode;
  final bool planMode;
  final bool autoApply;
  final bool hero;
  final VoidCallback? onOpenFiles;
  final VoidCallback? onOpenModels;
  final VoidCallback? onPickImage;

  const Composer({
    super.key,
    required this.state,
    required this.controller,
    required this.onSubmit,
    required this.onPlanMode,
    required this.planMode,
    this.autoApply = false,
    this.hero = false,
    this.onOpenFiles,
    this.onOpenModels,
    this.onPickImage,
  });

  @override
  State<Composer> createState() => _ComposerState();
}

class _ComposerState extends State<Composer> {
  final FocusNode _focus = FocusNode();

  @override
  void initState() {
    super.initState();
    _focus.addListener(() {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final cfg = widget.state.models.get('default');
    final bool busy = widget.state.busy;

    return Padding(
      padding: widget.hero
          ? EdgeInsets.zero
          : const EdgeInsets.fromLTRB(24, 0, 24, 10),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 760),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              AnimatedContainer(
                duration: const Duration(milliseconds: 120),
                padding: const EdgeInsets.only(top: 8),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(28),
                  border: Border.all(
                    color: _focus.hasFocus
                        ? AppColors.ink4.withValues(alpha: 0.55)
                        : AppColors.lineStrong,
                    width: _focus.hasFocus ? 1 : 0.7,
                  ),
                  boxShadow: const <BoxShadow>[
                    BoxShadow(
                      color: Color(0x0D000000),
                      blurRadius: 18,
                      offset: Offset(0, 5),
                    ),
                  ],
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    if (widget.state.draftAttachments.isNotEmpty)
                      _AttachmentStrip(state: widget.state),
                    TextField(
                      controller: widget.controller,
                      focusNode: _focus,
                      minLines: widget.hero ? 2 : 1,
                      maxLines: widget.hero ? 5 : 7,
                      style: const TextStyle(
                          fontSize: 14, height: 1.65, color: AppColors.ink),
                      decoration: const InputDecoration(
                        filled: false,
                        border: InputBorder.none,
                        enabledBorder: InputBorder.none,
                        focusedBorder: InputBorder.none,
                        hintText: '描述你想要构建的内容, / 调用指令, @ 文件或对话',
                        hintStyle:
                            TextStyle(color: AppColors.ink4, fontSize: 14),
                        contentPadding: EdgeInsets.fromLTRB(14, 2, 14, 4),
                      ),
                      onSubmitted: (_) {
                        if (!busy) widget.onSubmit();
                      },
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(10, 2, 8, 8),
                      child: Row(
                        children: <Widget>[
                          _RoundIconButton(
                            icon: Icons.add_rounded,
                            tooltip: '文件',
                            onTap: widget.onOpenFiles ?? () {},
                          ),
                          const SizedBox(width: 4),
                          _RoundIconButton(
                            icon: Icons.image_outlined,
                            tooltip: '图片（也可以把图片拖进项目再选）',
                            onTap: widget.onPickImage ??
                                widget.onOpenFiles ??
                                () {},
                          ),
                          const SizedBox(width: 8),
                          _PlanModeChip(
                            planMode: widget.planMode,
                            autoApply: widget.autoApply,
                            onPick: widget.onPlanMode,
                          ),
                          const SizedBox(width: 4),
                          _ToolModeChip(state: widget.state),
                          const Spacer(),
                          Flexible(
                            child: _ModelEffortButton(
                              state: widget.state,
                              cfg: cfg,
                            ),
                          ),
                          const SizedBox(width: 8),
                          _SendButton(
                            busy: busy,
                            onTap:
                                busy ? widget.state.cancelAll : widget.onSubmit,
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 5),
              if (busy)
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: <Widget>[
                    const Text('执行中…',
                        style:
                            TextStyle(fontSize: 11.5, color: AppColors.ink3)),
                    const SizedBox(width: 8),
                    InkWell(
                      onTap: widget.state.cancelAll,
                      child: const Text('停止',
                          style:
                              TextStyle(fontSize: 11.5, color: AppColors.ink2)),
                    ),
                  ],
                )
              else
                const Text(
                  'Enter 发送 · Shift+Enter 换行',
                  style: TextStyle(fontSize: 11.5, color: AppColors.ink4),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 发送框内的模型 / 思考强度弹层（参考 Codex：档位大标题 + 模型名 + 滑杆圆点）。
/// 用 Overlay 自行定位在按钮上方，避免菜单被窗口底部裁掉。
/// 档位优先取上游声明的 reasoning_efforts，未声明时允许手工添加。
class _ModelEffortButton extends StatefulWidget {
  final AppState state;
  final core.ModelConfig? cfg;
  const _ModelEffortButton({required this.state, required this.cfg});

  @override
  State<_ModelEffortButton> createState() => _ModelEffortButtonState();
}

class _ModelEffortButtonState extends State<_ModelEffortButton>
    with SingleTickerProviderStateMixin {
  final GlobalKey _key = GlobalKey();
  OverlayEntry? _entry;
  late final AnimationController _anim;
  bool _busy = false;

  static const double _menuW = 336;

  core.ModelConfig? get _cfg => widget.state.models.get('default');

  List<String> get _efforts {
    final core.ModelConfig? c = _cfg;
    if (c == null) return const <String>[];
    final List<String> out = <String>[...c.effortOptions];
    final String cur = c.thinkingLevel;
    if (cur.isNotEmpty && cur != 'default' && !out.contains(cur)) out.add(cur);
    return out;
  }

  List<String> get _models {
    final core.ModelConfig? c = _cfg;
    if (c == null) return const <String>[];
    if (c.availableModels.isNotEmpty) return c.availableModels;
    return <String>[c.modelId];
  }

  String get _label => _cfg == null ? '未配置模型' : _cfg!.modelId;

  String get _effortLabel {
    final String l = _cfg?.thinkingLevel ?? 'default';
    return l == 'default' || l.isEmpty ? '默认' : l;
  }

  @override
  void initState() {
    super.initState();
    _anim = AnimationController(
        vsync: this, duration: const Duration(milliseconds: 180));
  }

  @override
  void dispose() {
    _anim.dispose();
    _close(immediate: true);
    super.dispose();
  }

  bool get _isOpen => _entry != null;

  void _open() {
    if (_entry != null || _cfg == null) return;
    final RenderBox? box =
        _key.currentContext?.findRenderObject() as RenderBox?;
    if (box == null) return;
    final Offset pos = box.localToGlobal(Offset.zero);
    final Size screen = MediaQuery.of(context).size;
    final double left = (pos.dx + box.size.width - _menuW)
        .clamp(8.0, screen.width - _menuW - 8);
    // 弹层整体浮在发送框卡片上方，而不是压在档位行上。
    final double bottom =
        (screen.height - pos.dy + 8 + 96).clamp(8.0, screen.height);
    _entry = OverlayEntry(
      builder: (BuildContext ctx) => Stack(
        children: <Widget>[
          Positioned.fill(
            child: GestureDetector(
              behavior: HitTestBehavior.translucent,
              onTap: _close,
            ),
          ),
          Positioned(
            left: left,
            bottom: bottom,
            width: _menuW,
            child: Material(
              color: Colors.transparent,
              child: FadeTransition(
                opacity: _anim,
                child: ScaleTransition(
                  alignment: Alignment.bottomRight,
                  scale: Tween<double>(begin: 0.97, end: 1).animate(
                    CurvedAnimation(parent: _anim, curve: Curves.easeOutCubic),
                  ),
                  child: Container(
                    padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(20),
                      border:
                          Border.all(color: AppColors.lineStrong, width: 0.8),
                      boxShadow: const <BoxShadow>[
                        BoxShadow(
                            color: Color(0x1F000000),
                            blurRadius: 28,
                            offset: Offset(0, 8)),
                      ],
                    ),
                    child: _panel(),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
    Overlay.of(context).insert(_entry!);
    _anim.forward(from: 0);
    setState(() {});
  }

  void _close({bool immediate = false}) {
    final OverlayEntry? e = _entry;
    if (e == null) return;
    _entry = null;
    if (immediate) {
      e.remove();
    } else {
      _anim.reverse().whenComplete(e.remove);
    }
    if (mounted) setState(() {});
  }

  Future<void> _save({
    String? modelId,
    String? thinkingLevel,
    List<String>? efforts,
  }) async {
    final core.ModelConfig? c = _cfg;
    if (c == null || _busy) return;
    setState(() => _busy = true);
    try {
      await widget.state.saveModel(
        baseUrl: c.baseUrl,
        modelId: modelId ?? c.modelId,
        apiKey: '',
        thinkingLevel: thinkingLevel,
        availableModels: c.availableModels,
        reasoningEfforts: efforts ?? c.reasoningEfforts,
      );
    } finally {
      if (mounted) {
        setState(() => _busy = false);
        if (_isOpen) {
          // 面板内容随档位变化，重建 Overlay。
          _entry!.markNeedsBuild();
        }
      }
    }
  }

  Widget _panel() {
    final List<String> efforts = _efforts;
    final String cur = _cfg?.thinkingLevel ?? 'default';
    final int idx = () {
      if (efforts.isEmpty) return 0;
      final int i = efforts.indexOf(cur);
      return i < 0 ? 0 : i;
    }();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        AnimatedSwitcher(
          duration: const Duration(milliseconds: 160),
          transitionBuilder: (Widget child, Animation<double> a) {
            return FadeTransition(
              opacity: a,
              child: SlideTransition(
                position: Tween<Offset>(
                        begin: const Offset(0, 0.16), end: Offset.zero)
                    .animate(a),
                child: child,
              ),
            );
          },
          child: Text(
            _effortLabel,
            key: ValueKey<String>(_effortLabel),
            textAlign: TextAlign.center,
            style: const TextStyle(
              fontSize: 21,
              fontWeight: FontWeight.w600,
              color: AppColors.ink,
            ),
          ),
        ),
        const SizedBox(height: 4),
        Center(
          child: DropdownButtonHideUnderline(
            child: DropdownButton<String>(
              value: _models.contains(_cfg?.modelId)
                  ? _cfg!.modelId
                  : (_models.isEmpty ? null : _models.first),
              isDense: true,
              alignment: Alignment.center,
              borderRadius: BorderRadius.circular(12),
              style: const TextStyle(fontSize: 12.5, color: AppColors.ink2),
              items: _models
                  .map((String m) => DropdownMenuItem<String>(
                        value: m,
                        child: Text(m),
                      ))
                  .toList(),
              onChanged: (String? v) {
                if (v != null) _save(modelId: v);
              },
            ),
          ),
        ),
        const SizedBox(height: 8),
        if (efforts.isEmpty)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 6),
            child: Text(
              '上游 /models 未声明思考档位，可在设置 → 模型里勾选通用档位（low / high / xhigh 等）。',
              style:
                  TextStyle(fontSize: 11.5, color: AppColors.ink4, height: 1.6),
            ),
          )
        else ...<Widget>[
          Padding(
            padding: const EdgeInsets.only(top: 2, bottom: 4),
            child: _PillSlider(
              stops: efforts,
              index: idx.toDouble(),
              onDragEnd: (int i) => _save(thinkingLevel: efforts[i]),
            ),
          ),
        ],
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    return Material(
      key: _key,
      color: Colors.transparent,
      borderRadius: BorderRadius.circular(8),
      child: InkWell(
        borderRadius: BorderRadius.circular(8),
        hoverColor: AppColors.bgHover,
        onTap: () => _isOpen ? _close() : _open(),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              const Icon(Icons.memory_rounded, size: 14, color: AppColors.ink2),
              const SizedBox(width: 5),
              Flexible(
                child: Text(
                  _label,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w500,
                    color: AppColors.ink2,
                  ),
                ),
              ),
              if (_effortLabel != '默认') ...<Widget>[
                const SizedBox(width: 5),
                Text(
                  '· $_effortLabel',
                  style: const TextStyle(fontSize: 11, color: AppColors.ink4),
                ),
              ],
              const SizedBox(width: 4),
              const Icon(Icons.expand_more_rounded,
                  size: 14, color: AppColors.ink4),
            ],
          ),
        ),
      ),
    );
  }
}

/// 待发附件条：缩略图 + 文件名 + 移除。与网页端粘贴后的同名 chip 一致。
class _AttachmentStrip extends StatelessWidget {
  final AppState state;
  const _AttachmentStrip({required this.state});

  @override
  Widget build(BuildContext context) {
    final String? root = state.workspace?.project.rootPath;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 2),
      child: Wrap(
        spacing: 8,
        runSpacing: 8,
        children: state.draftAttachments.map((String rel) {
          return Container(
            width: 62,
            height: 62,
            clipBehavior: Clip.antiAlias,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: AppColors.lineStrong, width: 0.6),
              color: AppColors.bgMuted,
            ),
            child: Stack(
              fit: StackFit.expand,
              children: <Widget>[
                if (root != null)
                  Image.file(
                    File('$root/$rel'),
                    fit: BoxFit.cover,
                    errorBuilder: (_, __, ___) => const Center(
                      child: Icon(Icons.broken_image_outlined,
                          size: 16, color: AppColors.ink4),
                    ),
                  ),
                Positioned(
                  top: 2,
                  right: 2,
                  child: InkWell(
                    onTap: () => state.removeAttachment(rel),
                    child: Container(
                      width: 18,
                      height: 18,
                      decoration: const BoxDecoration(
                        color: Color(0x8C000000),
                        shape: BoxShape.circle,
                      ),
                      child: const Icon(Icons.close_rounded,
                          size: 12, color: Colors.white),
                    ),
                  ),
                ),
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  child: Container(
                    color: const Color(0x66000000),
                    padding: const EdgeInsets.symmetric(
                        horizontal: 3, vertical: 2),
                    child: Text(
                      rel.split(RegExp(r'[/\\]')).last,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          fontSize: 8.5, color: Colors.white),
                    ),
                  ),
                ),
              ],
            ),
          );
        }).toList(growable: false),
      ),
    );
  }
}

class _RoundIconButton extends StatelessWidget {
  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;
  const _RoundIconButton(
      {required this.icon, required this.tooltip, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: Material(
        color: AppColors.sidebar,
        shape: const CircleBorder(),
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: onTap,
          child: SizedBox(
            width: 32,
            height: 32,
            child: Icon(icon, size: 17, color: AppColors.ink),
          ),
        ),
      ),
    );
  }
}

/// 执行方式芯片：直接执行 / 计划后确认 / 计划后自动应用（Claude Code / Codex 风格弹层）。
class _PlanModeChip extends StatelessWidget {
  final bool planMode;
  final bool autoApply;
  final ValueChanged<String> onPick;

  const _PlanModeChip({
    required this.planMode,
    required this.autoApply,
    required this.onPick,
  });

  String get _mode => !planMode ? 'off' : (autoApply ? 'auto' : 'plan');

  @override
  Widget build(BuildContext context) {
    final String label = _mode == 'auto' ? '计划 · 自动' : '计划';
    final bool on = _mode != 'off';
    return PopupMenuButton<String>(
      tooltip: '执行方式',
      offset: const Offset(0, -6),
      color: AppColors.bg,
      elevation: 16,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: const BorderSide(color: AppColors.line, width: 0.5),
      ),
      padding: EdgeInsets.zero,
      onSelected: onPick,
      itemBuilder: (BuildContext ctx) => <PopupMenuEntry<String>>[
        _planEntry('off', '直接执行', '边想边改，改完立即落盘（默认）'),
        _planEntry('plan', '计划后确认', '只算出 diff，你点「应用」才写盘'),
        _planEntry('auto', '计划后自动应用', '算出 diff 直接写盘，可一键撤销'),
      ],
      child: Container(
        height: 28,
        padding: const EdgeInsets.symmetric(horizontal: 8),
        decoration: BoxDecoration(
          color: on
              ? (_mode == 'auto' ? AppColors.ink : AppColors.bgActive)
              : Colors.transparent,
          borderRadius: BorderRadius.circular(8),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(Icons.format_list_bulleted_rounded,
                size: 14,
                color: _mode == 'auto' ? AppColors.bg : AppColors.ink2),
            const SizedBox(width: 5),
            Text(
              label,
              style: TextStyle(
                fontSize: 12,
                color: _mode == 'auto' ? AppColors.bg : AppColors.ink2,
                fontWeight: on ? FontWeight.w600 : FontWeight.w400,
              ),
            ),
            const SizedBox(width: 2),
            Icon(Icons.keyboard_arrow_down_rounded,
                size: 14,
                color: _mode == 'auto'
                    ? AppColors.bg.withValues(alpha: 0.7)
                    : AppColors.ink4),
          ],
        ),
      ),
    );
  }

  PopupMenuEntry<String> _planEntry(String id, String title, String desc) {
    final bool sel = id == _mode;
    return PopupMenuItem<String>(
      value: id,
      height: 52,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Padding(
            padding: const EdgeInsets.only(top: 2, right: 8),
            child: Icon(Icons.check_rounded,
                size: 15,
                color: sel ? AppColors.ink : Colors.transparent),
          ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Text(title,
                    style: const TextStyle(fontSize: 12.5, color: AppColors.ink)),
                const SizedBox(height: 1),
                Text(desc,
                    style:
                        const TextStyle(fontSize: 11, color: AppColors.ink4)),
              ],
            ),
          ),
        ],
      ),
    );
  }
}


/// 工具档位芯片：精简 / 标准 / 全部。与网页端 `工具 · 精简` 对应同一套语义。
class _ToolModeChip extends StatelessWidget {
  final AppState state;
  const _ToolModeChip({required this.state});

  static const Map<String, List<String>> _meta = <String, List<String>>{
    'minimal': <String>['精简', '只留读写执行几个必需工具，模型更省心'],
    'standard': <String>['标准', '按任务相关度展开相关工具（默认）'],
    'full': <String>['全部', '所有工具一次性下发，适合复杂长任务'],
  };

  @override
  Widget build(BuildContext context) {
    final String mode = AgentToolRegistry.toolModes.contains(state.toolMode)
        ? state.toolMode
        : 'standard';
    final String label = _meta[mode]![0];
    return PopupMenuButton<String>(
      tooltip: '工具档位',
      offset: const Offset(0, -6),
      color: AppColors.bg,
      elevation: 16,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: const BorderSide(color: AppColors.line, width: 0.5),
      ),
      padding: EdgeInsets.zero,
      onSelected: state.setToolMode,
      itemBuilder: (BuildContext ctx) => AgentToolRegistry.toolModes
          .map((String m) => _entry(m, mode))
          .toList(growable: false),
      child: Container(
        height: 28,
        padding: const EdgeInsets.symmetric(horizontal: 8),
        decoration: BoxDecoration(
          color: mode == 'standard' ? Colors.transparent : AppColors.bgActive,
          borderRadius: BorderRadius.circular(8),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(Icons.tune_rounded,
                size: 14,
                color: mode == 'standard' ? AppColors.ink3 : AppColors.ink2),
            const SizedBox(width: 5),
            Text(
              '工具 · $label',
              style: TextStyle(
                fontSize: 12,
                color: mode == 'standard' ? AppColors.ink3 : AppColors.ink2,
                fontWeight: mode == 'standard' ? FontWeight.w400 : FontWeight.w600,
              ),
            ),
            const SizedBox(width: 2),
            const Icon(Icons.keyboard_arrow_down_rounded,
                size: 14, color: AppColors.ink4),
          ],
        ),
      ),
    );
  }

  PopupMenuEntry<String> _entry(String id, String current) {
    final bool sel = id == current;
    final List<String> m = _meta[id]!;
    return PopupMenuItem<String>(
      value: id,
      height: 52,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Padding(
            padding: const EdgeInsets.only(top: 2, right: 8),
            child: Icon(Icons.check_rounded,
                size: 15, color: sel ? AppColors.ink : Colors.transparent),
          ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Text('工具 · ${m[0]}',
                    style: const TextStyle(fontSize: 12.5, color: AppColors.ink)),
                const SizedBox(height: 1),
                Text(m[1],
                    style:
                        const TextStyle(fontSize: 11, color: AppColors.ink4)),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _SendButton extends StatelessWidget {
  final bool busy;
  final VoidCallback onTap;
  const _SendButton({required this.busy, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: busy ? '停止生成' : '发送消息',
      child: Material(
        color: AppColors.ink,
        shape: const CircleBorder(),
        child: InkWell(
          customBorder: const CircleBorder(),
          hoverColor: AppColors.accentHover,
          onTap: onTap,
          child: SizedBox(
            width: 32,
            height: 32,
            child: Icon(
              busy ? Icons.stop_rounded : Icons.arrow_upward_rounded,
              size: 17,
              color: Colors.white,
            ),
          ),
        ),
      ),
    );
  }
}

/// Codex 风格思考强度胶囊滑杆：整条胶囊填充 + 档位圆点 + 大号白色滑块，
/// 拖动时跟手，松手吸附到最近档位并回弹。
class _PillSlider extends StatefulWidget {
  final List<String> stops;
  final double index;
  final ValueChanged<int> onDragEnd;
  const _PillSlider({
    required this.stops,
    required this.index,
    required this.onDragEnd,
  });

  @override
  State<_PillSlider> createState() => _PillSliderState();
}

class _PillSliderState extends State<_PillSlider>
    with SingleTickerProviderStateMixin {
  static const double _trackH = 30;
  static const double _thumb = 34;
  static const double _pad = 15;

  double? _drag; // 拖动中的连续位置（0..1）
  bool _active = false;
  late final AnimationController _meteor = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 2800),
  );

  @override
  void dispose() {
    _settleTimer?.cancel();
    _meteor.dispose();
    super.dispose();
  }

  /// 只在滑到最高档时跑流星动画，其它档位不占 CPU。
  void _syncMeteor(bool maxed) {
    if (maxed && !_meteor.isAnimating) {
      _meteor.repeat();
    } else if (!maxed && _meteor.isAnimating) {
      _meteor.stop();
    }
  }

  int get _last => (widget.stops.length - 1).clamp(0, 1 << 20);
  double get _rest => _last == 0 ? 0 : (widget.index.clamp(0, _last) / _last);
  double get _pct => _drag ?? _rest;

  void _update(double dx, double width) {
    final double usable = (width - _pad * 2).clamp(1, double.infinity);
    final double p = ((dx - _pad) / usable).clamp(0.0, 1.0);
    setState(() => _drag = p);
  }

  @override
  void didUpdateWidget(covariant _PillSlider oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 外部认可了新档位：这时才放开拖拽值，视觉不会先弹回旧位置。
    if (_drag != null &&
        widget.index.clamp(0, _last).toInt() == _pendingIndex) {
      setState(() => _drag = null);
      _settleTimer?.cancel();
    }
  }

  int? _pendingIndex;
  Timer? _settleTimer;

  void _settle() {
    if (_drag == null) return;
    final int i = (_drag! * _last).round().clamp(0, _last);
    final int cur = widget.index.clamp(0, _last).toInt();
    if (widget.stops[i] == widget.stops[cur]) {
      setState(() {
        _drag = null;
        _active = false;
      });
      return;
    }
    // 先吸附到目标档位（不清 _drag），再让外部保存；
    // 旧写法先清 _drag 会立刻回到旧档位，看起来像"弹回去再滑过来"。
    setState(() {
      _drag = _last == 0 ? 0 : i / _last;
      _active = false;
    });
    _pendingIndex = i;
    widget.onDragEnd(i);
    // 兜底：外部没认可（保存失败 / 档位一样）就放回真实位置，避免状态说谎。
    _settleTimer?.cancel();
    _settleTimer = Timer(const Duration(milliseconds: 900), () {
      if (!mounted || _drag == null) return;
      if (widget.index.clamp(0, _last).toInt() != i) {
        setState(() => _drag = null);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final bool animate = _drag == null;
    final bool maxed = _last > 0 && _pct >= 0.995;
    _syncMeteor(maxed);
    return SizedBox(
      height: _trackH + 14,
      child: LayoutBuilder(
        builder: (BuildContext context, BoxConstraints c) {
          final double w = c.maxWidth;
          final double usable = (w - _pad * 2).clamp(1, double.infinity);
          final double cx = _pad + _pct * usable;
          return GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTapDown: (TapDownDetails d) {
              setState(() => _active = true);
              _update(d.localPosition.dx, w);
            },
            onTapUp: (TapUpDetails _) => _settle(),
            onHorizontalDragStart: (DragStartDetails d) {
              setState(() => _active = true);
              _update(d.localPosition.dx, w);
            },
            onHorizontalDragUpdate: (DragUpdateDetails d) =>
                _update(d.localPosition.dx, w),
            onHorizontalDragEnd: (DragEndDetails _) => _settle(),
            onHorizontalDragCancel: _settle,
            child: Stack(
              clipBehavior: Clip.none,
              alignment: Alignment.center,
              children: <Widget>[
                // 轨道
                Positioned(
                  left: 0,
                  right: 0,
                  height: _trackH,
                  child: Container(
                    decoration: BoxDecoration(
                      color: const Color(0xFFECECEE),
                      borderRadius: BorderRadius.circular(999),
                    ),
                  ),
                ),
                // 填充（最高档时夜空中划过流星）
                Positioned(
                  left: 0,
                  width: cx.clamp(_pad * 0.6, w),
                  height: _trackH,
                  child: AnimatedContainer(
                    duration: animate
                        ? const Duration(milliseconds: 220)
                        : Duration.zero,
                    curve: Curves.easeOutCubic,
                    decoration: BoxDecoration(
                      color: AppColors.ink,
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: maxed
                        ? ClipRRect(
                            borderRadius: BorderRadius.circular(999),
                            child: AnimatedBuilder(
                              animation: _meteor,
                              builder: (BuildContext context, Widget? _) =>
                                  CustomPaint(
                                painter: _MeteorPainter(_meteor.value),
                                size: Size.infinite,
                              ),
                            ),
                          )
                        : null,
                  ),
                ),
                // 档位圆点
                for (int i = 0; i <= _last; i++)
                  Positioned(
                    left: _pad + (_last == 0 ? 0 : i / _last) * usable - 2.5,
                    child: Container(
                      width: 5,
                      height: 5,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: (_last == 0 ? 0 : i / _last) <= _pct + 1e-6
                            ? Colors.white.withValues(alpha: 0.75)
                            : const Color(0xFFB9BAC0),
                      ),
                    ),
                  ),
                // 滑块
                AnimatedPositioned(
                  duration: animate
                      ? const Duration(milliseconds: 220)
                      : Duration.zero,
                  curve: Curves.easeOutCubic,
                  left: (cx - _thumb / 2).clamp(0.0, w - _thumb),
                  child: AnimatedScale(
                    duration: const Duration(milliseconds: 140),
                    curve: Curves.easeOut,
                    scale: _active ? 1.1 : 1,
                    child: Container(
                      width: _thumb,
                      height: _thumb,
                      decoration: BoxDecoration(
                        color: Colors.white,
                        shape: BoxShape.circle,
                        boxShadow: <BoxShadow>[
                          if (maxed)
                            BoxShadow(
                              color: Colors.white.withValues(alpha: 0.9),
                              blurRadius: 14,
                              spreadRadius: 1,
                            ),
                          BoxShadow(
                            color: Colors.black
                                .withValues(alpha: _active ? 0.26 : 0.16),
                            blurRadius: _active ? 16 : 9,
                            offset: const Offset(0, 3),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}

/// 最高档的夜空：几道斜向流星 + 稀疏星点，克制不抢戏。
class _MeteorPainter extends CustomPainter {
  _MeteorPainter(this.t);
  final double t;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 0 || size.height <= 0) return;
    final math.Random rnd = math.Random(7);
    // 星点：位置固定，亮度随动画缓慢呼吸。
    for (int i = 0; i < 7; i++) {
      final double x = rnd.nextDouble() * size.width;
      final double y = 3 + rnd.nextDouble() * (size.height - 6);
      final double tw = 0.5 + 0.5 * math.sin((t * 2 + i * 0.37) * math.pi * 2);
      canvas.drawCircle(
        Offset(x, y),
        0.9,
        Paint()..color = Colors.white.withValues(alpha: 0.10 + 0.20 * tw),
      );
    }
    // 流星：九条错峰，斜向拖尾 + 亮头（拉满才有，密度与亮度对齐网页端）。
    const List<double> tops = <double>[
      0.22, 0.64, 0.36, 0.74, 0.46, 0.24, 0.68, 0.30, 0.54, 0.78, 0.42, 0.60,
    ];
    const List<double> lens = <double>[
      128, 92, 150, 80, 118, 74, 136, 86, 106, 78, 140, 96,
    ];
    for (int i = 0; i < tops.length; i++) {
      final double phase = i * 0.133;
      final double p = (t + phase) % 1.0;
      final double travel = size.width + 90;
      final Offset head =
          Offset(-70 + p * travel, size.height * tops[i]);
      final double len = lens[i];
      const double angle = 0.26;
      final Offset tail =
          head - Offset(math.cos(angle) * len, math.sin(angle) * len);
      final double fade = math.sin(math.pi * p).clamp(0.0, 1.0);
      final Paint tailPaint = Paint()
        ..strokeWidth = 1.8
        ..strokeCap = StrokeCap.round
        ..shader = ui.Gradient.linear(
          tail,
          head,
          <Color>[
            Colors.white.withValues(alpha: 0),
            Colors.white.withValues(alpha: 0.34 * fade),
            Colors.white.withValues(alpha: 0.9 * fade),
          ],
          <double>[0, 0.34, 1],
        );
      canvas.drawLine(tail, head, tailPaint);
      // 亮头：小实心 + 一圈柔光，比单点更醒目。
      canvas.drawCircle(
        head,
        4.2,
        Paint()
          ..color = Colors.white.withValues(alpha: 0.32 * fade)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 4.5),
      );
      canvas.drawCircle(
        head,
        2.2,
        Paint()..color = Colors.white.withValues(alpha: 0.96 * fade),
      );
    }
  }

  @override
  bool shouldRepaint(covariant _MeteorPainter old) => old.t != t;
}
