import 'package:material_ui/material_ui.dart';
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
    final String modelLabel =
        cfg == null ? '未配置模型' : '${cfg.name} · ${cfg.modelId}';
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
                            child: _ChipButton(
                              icon: Icons.memory_rounded,
                              label: modelLabel,
                              active: false,
                              onTap: widget.onOpenModels ?? () {},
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
