import 'package:material_ui/material_ui.dart';
import 'package:forgeai_core/forgeai_core.dart' as core;
import '../../state/app_state.dart';
import '../../theme.dart';

/// 模型面板：查看已配置模型 + 添加/更新 OpenAI 兼容模型 + 连接测试。
class ModelsPanel extends StatefulWidget {
  final AppState state;
  const ModelsPanel({super.key, required this.state});

  @override
  State<ModelsPanel> createState() => _ModelsPanelState();
}

class _ModelsPanelState extends State<ModelsPanel> {
  final TextEditingController _base = TextEditingController();
  final TextEditingController _modelId = TextEditingController();
  final TextEditingController _key = TextEditingController();
  String _msg = '';
  bool _testing = false;

  @override
  void initState() {
    super.initState();
    final core.ModelConfig? cfg = widget.state.models.get('default');
    if (cfg != null) {
      _base.text = cfg.baseUrl;
      _modelId.text = cfg.modelId;
    }
  }

  @override
  void dispose() {
    _base.dispose();
    _modelId.dispose();
    _key.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final String base = _base.text.trim();
    final String modelId = _modelId.text.trim();
    if (base.isEmpty || modelId.isEmpty) {
      setState(() => _msg = '请填写 Base URL 与模型 ID');
      return;
    }
    try {
      await widget.state.saveModel(
        baseUrl: base,
        modelId: modelId,
        apiKey: _key.text.trim(),
      );
      _key.clear();
      if (mounted) setState(() => _msg = '已保存（API Key 已 AEAD 加密持久化）');
    } catch (e) {
      if (mounted) setState(() => _msg = '保存失败：$e');
    }
  }

  Future<void> _test() async {
    setState(() {
      _testing = true;
      _msg = '正在测试连接…';
    });
    final bool ok = await widget.state.testModel();
    if (!mounted) return;
    setState(() {
      _testing = false;
      _msg = ok ? '连接成功' : '连接失败，请检查 Base URL / Key / 网络';
    });
  }

  @override
  Widget build(BuildContext context) {
    final List<core.ModelConfig> list = widget.state.models.all;
    return ListView(
      padding: const EdgeInsets.all(14),
      children: <Widget>[
        const _SecTitle('已配置模型'),
        if (list.isEmpty)
          Container(
            padding: const EdgeInsets.symmetric(vertical: 22),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: AppColors.bgSubtle,
              borderRadius: BorderRadius.circular(11),
              border: Border.all(color: AppColors.line),
            ),
            child: const Text('还没有模型配置，请在下方添加',
                style: TextStyle(fontSize: 12, color: AppColors.ink4)),
          )
        else
          ...list.map((core.ModelConfig m) => Container(
                margin: const EdgeInsets.only(bottom: 8),
                padding: const EdgeInsets.all(11),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(11),
                  border: Border.all(color: AppColors.line),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Row(
                      children: <Widget>[
                        Text(
                          m.name,
                          style: const TextStyle(
                              fontSize: 12.5, fontWeight: FontWeight.w600),
                        ),
                        const SizedBox(width: 8),
                        Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 7, vertical: 1.5),
                          decoration: BoxDecoration(
                            color: AppColors.accentSoft,
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Text(
                            m.modelId,
                            style: const TextStyle(
                              fontSize: 10.5,
                              fontWeight: FontWeight.w600,
                              color: AppColors.accent,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 5),
                    Text(
                      m.baseUrl,
                      style: const TextStyle(
                        fontFamily: 'monospace',
                        fontSize: 11,
                        color: AppColors.ink3,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      'Key 引用：${m.apiKeyRef}',
                      style: const TextStyle(
                          fontSize: 10.5, color: AppColors.ink4),
                    ),
                  ],
                ),
              )),
        const SizedBox(height: 16),
        const _SecTitle('添加 / 更新模型'),
        Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(11),
            border: Border.all(color: AppColors.line),
          ),
          child: Column(
            children: <Widget>[
              TextField(
                controller: _base,
                decoration: const InputDecoration(
                  labelText: 'Base URL',
                  hintText: 'https://api.openai.com/v1',
                ),
              ),
              const SizedBox(height: 9),
              TextField(
                controller: _modelId,
                decoration: const InputDecoration(
                  labelText: '模型 ID',
                  hintText: 'gpt-4o-mini / deepseek-chat …',
                ),
              ),
              const SizedBox(height: 9),
              TextField(
                controller: _key,
                obscureText: true,
                decoration: const InputDecoration(
                  labelText: 'API Key（ChaCha20-Poly1305 加密存储）',
                  hintText: 'sk-…',
                ),
              ),
              const SizedBox(height: 10),
              Row(
                children: <Widget>[
                  ElevatedButton(
                    onPressed: _save,
                    style: ElevatedButton.styleFrom(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 12, vertical: 8),
                      minimumSize: Size.zero,
                      textStyle: const TextStyle(fontSize: 12),
                    ),
                    child: const Text('保存配置'),
                  ),
                  const SizedBox(width: 8),
                  OutlinedButton(
                    onPressed: _testing ? null : _test,
                    style: OutlinedButton.styleFrom(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 11, vertical: 8),
                      minimumSize: Size.zero,
                      textStyle: const TextStyle(fontSize: 12),
                    ),
                    child: const Text('测试连接'),
                  ),
                ],
              ),
              if (_msg.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: SizedBox(
                    width: double.infinity,
                    child: Text(
                      _msg,
                      style:
                          const TextStyle(fontSize: 11.5, color: AppColors.ink3),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

class _SecTitle extends StatelessWidget {
  final String text;
  const _SecTitle(this.text);

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Text(
        text,
        style: const TextStyle(
          fontSize: 11.5,
          fontWeight: FontWeight.w700,
          color: AppColors.ink4,
          letterSpacing: 0.4,
        ),
      ),
    );
  }
}