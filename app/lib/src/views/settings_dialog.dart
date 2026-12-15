import 'package:material_ui/material_ui.dart';
import 'package:forgeai_core/forgeai_core.dart' as core;
import '../state/app_state.dart';
import '../platform/desktop_adapter.dart';

/// 设置页：模型配置、主/子 Agent 分配、无头服务开关与地址/Token 管理。
class SettingsDialog extends StatefulWidget {
  final AppState state;
  const SettingsDialog({super.key, required this.state});

  @override
  State<SettingsDialog> createState() => _SettingsDialogState();
}

class _SettingsDialogState extends State<SettingsDialog> {
  final TextEditingController _baseUrl = TextEditingController();
  final TextEditingController _keyRef = TextEditingController();
  final TextEditingController _modelId = TextEditingController();
  final TextEditingController _host = TextEditingController(text: '127.0.0.1');
  final TextEditingController _port = TextEditingController(text: '8787');
  String _message = '';

  @override
  Widget build(BuildContext context) {
    final adapter = DesktopAdapter();
    return AlertDialog(
      title: const Text('设置'),
      content: SizedBox(
        width: 520,
        height: 520,
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('OpenAI 兼容模型', style: TextStyle(fontWeight: FontWeight.bold)),
              TextField(controller: _baseUrl, decoration: const InputDecoration(labelText: 'Base URL')),
              TextField(controller: _keyRef, decoration: const InputDecoration(labelText: 'API Key 存储引用（不填写明文）')),
              TextField(controller: _modelId, decoration: const InputDecoration(labelText: '模型 ID')),
              ElevatedButton(
                onPressed: () {
                  widget.state.models.register(core.ModelConfig(
                    id: 'default', name: '默认模型',
                    baseUrl: _baseUrl.text.trim(),
                    apiKeyRef: _keyRef.text.trim(),
                    modelId: _modelId.text.trim(),
                  ));
                  setState(() => _message = '模型配置已保存（密钥仅引用，未写入配置）');
                },
                child: const Text('保存模型配置'),
              ),
              const Divider(),
              const Text('Agent 分配', style: TextStyle(fontWeight: FontWeight.bold)),
              ...widget.state.subAgents
                  .map((a) => Text('${a.role} → ${a.id} (${a.description})'))
                  .toList(),
              const Text('在代码中通过 master.roleAssignments 覆盖角色分配。',
                  style: TextStyle(fontSize: 12, color: Colors.grey)),
              const Divider(),
              const Text('Linux 无头网页服务',
                  style: TextStyle(fontWeight: FontWeight.bold)),
              if (!adapter.supportsHeadless)
                const Text('当前平台不支持无头模式（仅 Linux）。',
                    style: TextStyle(color: Colors.orange)),
              TextField(controller: _host, decoration: const InputDecoration(labelText: '监听地址')),
              TextField(controller: _port, decoration: const InputDecoration(labelText: '端口')),
              Row(
                children: [
                  ElevatedButton(
                    onPressed: adapter.supportsHeadless
                        ? () {
                            widget.state.headlessConfig.host = _host.text.trim();
                            widget.state.headlessConfig.port =
                                int.tryParse(_port.text.trim()) ?? 8787;
                            setState(() => _message =
                                '无头配置已更新: ${widget.state.headlessConfig.accessUrl}（请在无头入口启动）');
                          }
                        : null,
                    child: const Text('保存无头配置'),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Text(_message, style: const TextStyle(color: Colors.green)),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('关闭'),
        ),
      ],
    );
  }
}
