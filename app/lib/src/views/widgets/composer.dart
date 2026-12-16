import 'package:material_ui/material_ui.dart';
import 'package:forgeai_core/forgeai_core.dart' as core;
import '../../state/app_state.dart';
import '../../theme.dart';

/// DSH 风格输入卡片：28px 大圆角、发丝边框、轻阴影；
/// 顶部多行输入，底部 + / 计划 / 模型 / 圆形发送按钮。
class Composer extends StatefulWidget {
  final AppState state;
  final TextEditingController controller;
  final VoidCallback onSubmit;
  final ValueChanged<bool> onTogglePlan;
  final bool planMode;
  final bool hero;
  final VoidCallback? onOpenFiles;
  final VoidCallback? onOpenModels;

  const Composer({
    super.key,
    required this.state,
    required this.controller,
    required this.onSubmit,
    required this.onTogglePlan,
    required this.planMode,
    this.hero = false,
    this.onOpenFiles,
    this.onOpenModels,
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
                        hintStyle: TextStyle(color: AppColors.ink4, fontSize: 14),
                        contentPadding:
                            EdgeInsets.fromLTRB(14, 2, 14, 4),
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
                          const SizedBox(width: 8),
                          _ChipButton(
                            icon: Icons.format_list_bulleted_rounded,
                            label: '计划',
                            active: widget.planMode,
                            onTap: () =>
                                widget.onTogglePlan(!widget.planMode),
                          ),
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
                            onTap: busy
                                ? widget.state.cancelAll
                                : widget.onSubmit,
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
                          style: TextStyle(
                              fontSize: 11.5, color: AppColors.ink2)),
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
  final TextEditingController _custom = TextEditingController();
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
    _custom.dispose();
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
    final double left =
        (pos.dx + box.size.width - _menuW).clamp(8.0, screen.width - _menuW - 8);
    // 弹层整体浮在发送框卡片上方，而不是压在档位行上。
    final double bottom =
        (screen.height - pos.dy + 8 + 52).clamp(8.0, screen.height);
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
                    padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(20),
                      border: Border.all(
                          color: AppColors.lineStrong, width: 0.8),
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
              '上游 /models 未声明思考档位，可在下方手工添加（如 low / high / xhigh）。',
              style: TextStyle(
                  fontSize: 11.5, color: AppColors.ink4, height: 1.6),
            ),
          )
        else ...<Widget>[
          SliderTheme(
            data: SliderTheme.of(context).copyWith(
              trackHeight: 5,
              activeTrackColor: AppColors.ink,
              inactiveTrackColor: AppColors.lineStrong,
              thumbColor: Colors.white,
              overlayShape:
                  const RoundSliderOverlayShape(overlayRadius: 14),
              thumbShape: const RoundSliderThumbShape(
                enabledThumbRadius: 10,
                elevation: 3,
              ),
            ),
            child: Slider(
              value: idx.toDouble(),
              min: 0,
              max: (efforts.length - 1).toDouble(),
              divisions: efforts.length > 1 ? efforts.length - 1 : null,
              onChanged: efforts.length > 1
                  ? (double v) => _save(
                        thinkingLevel: efforts[
                            v.round().clamp(0, efforts.length - 1)],
                      )
                  : null,
            ),
          ),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: efforts.map((String e) {
              final bool on = e == cur;
              return GestureDetector(
                onTap: () => _save(thinkingLevel: e),
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 150),
                  padding:
                      const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
                  decoration: BoxDecoration(
                    color: on ? AppColors.bgActive : Colors.transparent,
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(
                    e,
                    style: TextStyle(
                      fontSize: 10.5,
                      fontWeight: on ? FontWeight.w600 : FontWeight.w400,
                      color: on ? AppColors.ink : AppColors.ink4,
                    ),
                  ),
                ),
              );
            }).toList(),
          ),
        ],
        const SizedBox(height: 12),
        Row(
          children: <Widget>[
            Expanded(
              child: SizedBox(
                height: 32,
                child: TextField(
                  controller: _custom,
                  style: const TextStyle(fontSize: 12),
                  decoration: InputDecoration(
                    isDense: true,
                    hintText: '自定义档位，如 xhigh',
                    hintStyle: const TextStyle(
                        fontSize: 12, color: AppColors.ink4),
                    contentPadding: const EdgeInsets.symmetric(
                        horizontal: 10, vertical: 8),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(8),
                      borderSide: const BorderSide(
                          color: AppColors.lineStrong, width: 0.8),
                    ),
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(8),
                      borderSide: const BorderSide(
                          color: AppColors.lineStrong, width: 0.8),
                    ),
                  ),
                  onSubmitted: (String _) => _addCustom(),
                ),
              ),
            ),
            const SizedBox(width: 6),
            TextButton(
              onPressed: _addCustom,
              child: const Text('添加', style: TextStyle(fontSize: 12)),
            ),
          ],
        ),
      ],
    );
  }

  void _addCustom() {
    final String v = _custom.text.trim();
    if (v.isEmpty) return;
    final List<String> next = <String>[..._efforts];
    if (!next.contains(v)) next.add(v);
    _custom.clear();
    _save(thinkingLevel: v, efforts: next);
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
              const Icon(Icons.memory_rounded,
                  size: 14, color: AppColors.ink2),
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

class _ChipButton extends StatelessWidget {
  final IconData icon;
  final String label;
  final bool active;
  final VoidCallback onTap;

  const _ChipButton({
    required this.icon,
    required this.label,
    required this.active,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: active ? AppColors.bgActive : Colors.transparent,
      borderRadius: BorderRadius.circular(8),
      child: InkWell(
        borderRadius: BorderRadius.circular(8),
        hoverColor: AppColors.bgHover,
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Icon(icon, size: 14, color: AppColors.ink2),
              const SizedBox(width: 5),
              Flexible(
                child: Text(
                  label,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w500,
                    color: AppColors.ink2,
                  ),
                ),
              ),
            ],
          ),
        ),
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
