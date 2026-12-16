import 'package:material_ui/material_ui.dart';
import '../state/app_state.dart';
import '../theme.dart';

/// 设置弹窗：数据与安全说明、Linux 无头服务地址配置。
class SettingsDialog extends StatefulWidget {
  final AppState state;
  const SettingsDialog({super.key, required this.state});

  @override
  State<SettingsDialog> createState() => _SettingsDialogState();
}

class _SettingsDialogState extends State<SettingsDialog> {
  late final TextEditingController _host;
  late final TextEditingController _port;
  String _msg = '';

  @override
  void initState() {
    super.initState();
    _host = TextEditingController(text: widget.state.headlessConfig.host);
    _port = TextEditingController(text: '${widget.state.headlessConfig.port}');
  }

  @override
  void dispose() {
    _host.dispose();
    _port.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      backgroundColor: Colors.white,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      title: const Text('设置', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
      content: SizedBox(
        width: 480,
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              const _Label('安全与存储'),
              const Text(
                '· API Key 以 ChaCha20-Poly1305 认证加密后保存在 ~/ForgeAI/data，文件权限 600\n'
                '· 机器种子随机生成（machine.seed），可用 FORGEAI_MACHINE_SEED 覆盖\n'
                '· 模型配置只保存 apiKeyRef，不写任何明文密钥\n'
                '· 工具写入/修改文件前自动生成版本快照，可撤销',
                style: TextStyle(fontSize: 12, color: AppColors.ink3, height: 1.7),
              ),
              const SizedBox(height: 16),
              const _Label('Linux 无头网页服务'),
              const Text(
                '桌面端与无头服务共享核心库；无头模式通过 headless/bin/serve.dart 启动。',
                style: TextStyle(fontSize: 12, color: AppColors.ink3),
              ),
              const SizedBox(height: 8),
              Row(
                children: <Widget>[
                  Expanded(
                    child: TextField(
                      controller: _host,
                      decoration: const InputDecoration(labelText: '监听地址'),
                    ),
                  ),
                  const SizedBox(width: 8),
                  SizedBox(
                    width: 100,
                    child: TextField(
                      controller: _port,
                      decoration: const InputDecoration(labelText: '端口'),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Row(
                children: <Widget>[
                  OutlinedButton(
                    onPressed: () {
                      widget.state.headlessConfig.host = _host.text.trim();
                      widget.state.headlessConfig.port =
                          int.tryParse(_port.text.trim()) ?? 8787;
                      setState(() => _msg =
                          '已更新配置：${widget.state.headlessConfig.accessUrl}');
                    },
                    child: const Text('保存无头配置'),
                  ),
                  const SizedBox(width: 10),
                  if (_msg.isNotEmpty)
                    Expanded(
                      child: Text(
                        _msg,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                            fontSize: 11.5, color: AppColors.ok),
                      ),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('关闭'),
        ),
      ],
    );
  }
}

class _Label extends StatelessWidget {
  final String text;
  const _Label(this.text);

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Text(
        text,
        style: const TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w700,
          color: AppColors.ink2,
        ),
      ),
    );
  }
}