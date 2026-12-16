import 'package:material_ui/material_ui.dart';
import '../../state/app_state.dart';
import '../../theme.dart';

/// 底部输入区：圆角卡片 + 自动增高输入框 + 计划模式/模型标签 + 发送/停止按钮。
class Composer extends StatefulWidget {
  final AppState state;
  final TextEditingController controller;
  final VoidCallback onSubmit;
  final ValueChanged<bool> onTogglePlan;
  final bool planMode;

  const Composer({
    super.key,
    required this.state,
    required this.controller,
    required this.onSubmit,
    required this.onTogglePlan,
    required this.planMode,
  });

  @override
  State<Composer> createState() => _ComposerState();
}

class _ComposerState extends State<Composer> {
  final FocusNode _focus = FocusNode();
  bool _focused = false;

  @override
  void initState() {
    super.initState();
    _focus.addListener(() {
      if (mounted) setState(() => _focused = _focus.hasFocus);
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

    return Container(
      padding: const EdgeInsets.fromLTRB(22, 8, 22, 12),
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: <Color>[Color(0x00FFFFFF), Color(0xFFFFFFFF)],
          stops: <double>[0, 0.7],
        ),
      ),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 860),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              AnimatedContainer(
                duration: const Duration(milliseconds: 140),
                padding: const EdgeInsets.fromLTRB(14, 10, 10, 8),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(
                    color: _focused ? AppColors.accent : AppColors.lineStrong,
                    width: _focused ? 1.4 : 1,
                  ),
                  boxShadow: <BoxShadow>[
                    BoxShadow(
                      color: _focused
                          ? const Color(0x1A2F54EB)
                          : const Color(0x14101828),
                      blurRadius: _focused ? 18 : 16,
                      offset: const Offset(0, 4),
                    ),
                  ],
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    TextField(
                      controller: widget.controller,
                      focusNode: _focus,
                      minLines: 1,
                      maxLines: 6,
                      style: const TextStyle(fontSize: 14, height: 1.55),
                      decoration: const InputDecoration(
                        filled: false,
                        border: InputBorder.none,
                        enabledBorder: InputBorder.none,
                        focusedBorder: InputBorder.none,
                        hintText: '描述你想要构建的内容…  Enter 发送，Shift+Enter 换行',
                        contentPadding: EdgeInsets.zero,
                      ),
                      onSubmitted: (_) {
                        if (!busy) widget.onSubmit();
                      },
                    ),
                    const SizedBox(height: 4),
                    Row(
                      children: <Widget>[
                        _ChipButton(
                          icon: Icons.format_list_bulleted_rounded,
                          label: '计划模式',
                          active: widget.planMode,
                          onTap: () => widget.onTogglePlan(!widget.planMode),
                        ),
                        const SizedBox(width: 6),
                        _ChipButton(
                          icon: Icons.memory_rounded,
                          label: modelLabel,
                          active: false,
                          onTap: () {},
                        ),
                        const Spacer(),
                        if (busy)
                          Padding(
                            padding: const EdgeInsets.only(right: 8),
                            child: Text(
                              '执行中…',
                              style: TextStyle(
                                fontSize: 11.5,
                                color: AppColors.accent.withValues(alpha: 0.85),
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ),
                        _SendButton(
                          busy: busy,
                          onTap: busy ? widget.state.cancelAll : widget.onSubmit,
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 8),
              const Text(
                'Enter 发送 · Shift+Enter 换行 · 修改文件前自动版本快照',
                style: TextStyle(fontSize: 10.5, color: AppColors.ink4),
              ),
            ],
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
      color: active ? AppColors.accentSoft : Colors.white,
      borderRadius: BorderRadius.circular(999),
      child: InkWell(
        borderRadius: BorderRadius.circular(999),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(999),
            border: Border.all(
                color: active ? AppColors.accentLine : AppColors.line),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Icon(icon,
                  size: 13,
                  color: active ? AppColors.accent : AppColors.ink3),
              const SizedBox(width: 5),
              Text(
                label,
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: active ? FontWeight.w600 : FontWeight.w400,
                  color: active ? AppColors.accent : AppColors.ink3,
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
      message: busy ? '取消当前任务' : '发送',
      child: Material(
        color: busy ? AppColors.err : AppColors.accent,
        borderRadius: BorderRadius.circular(10),
        child: InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: onTap,
          child: SizedBox(
            width: 34,
            height: 34,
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