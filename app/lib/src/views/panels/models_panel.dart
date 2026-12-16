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
  final TextEditingController _ctx = TextEditingController(text: '128000');
  bool _autoContext = true;
  double _compressRatio = 0.75;
  String _thinkingLevel = 'default';

  /// 已启用的思考档位（顺序按 [kEffortSeeds] 的升级顺序），不再让用户自由输入。
  final Set<String> _selectedEfforts = <String>{};

  /// 可选档位：内置升级序 ∪ 上游声明，永远只给有限几个。
  List<String> _candidates = <String>[...kEffortSeeds];
  final TextEditingController _thinkingBudget =
      TextEditingController(text: '0');
  String _msg = '';
  bool _testing = false;
  bool _discovering = false;

  @override
  void initState() {
    super.initState();
    final core.ModelConfig? cfg = widget.state.models.get('default');
    if (cfg != null) {
      _base.text = cfg.baseUrl;
      _modelId.text = cfg.modelId;
      _ctx.text = '${cfg.contextWindow}';
      _autoContext = cfg.contextWindowAuto;
      _compressRatio = cfg.contextCompressRatio;
      _thinkingLevel = cfg.thinkingLevel;
      _selectedEfforts.addAll(cfg.reasoningEfforts);
      _candidates = _merge(cfg.reasoningEfforts);
      _thinkingBudget.text = '${cfg.thinkingBudget}';
    }
  }

  @override
  void dispose() {
    _base.dispose();
    _modelId.dispose();
    _key.dispose();
    _ctx.dispose();
    _thinkingBudget.dispose();
    super.dispose();
  }

  int _manualContext() {
    final int? v = int.tryParse(_ctx.text.trim());
    return (v == null || v <= 0) ? 128000 : v;
  }

  int _effectivePreview(String modelId) {
    if (!_autoContext) return _manualContext();
    return core.ModelContextCatalog.resolve(
      modelId,
      fallback: _manualContext(),
    );
  }

  static List<String> _merge(List<String> extra) {
    final List<String> out = <String>[...kEffortSeeds];
    for (final String e in extra) {
      final String v = e.trim();
      if (v.isNotEmpty && !out.contains(v)) out.add(v);
    }
    return out;
  }

  List<String> get _effortList =>
      _candidates.where(_selectedEfforts.contains).toList(growable: false);

  String get _levelForSave =>
      _thinkingLevel.isEmpty ? 'default' : _thinkingLevel;

  Future<void> _discover() async {
    setState(() {
      _discovering = true;
      _msg = '正在读取上游模型与思考档位…';
    });
    final ({List<String> models, List<String> efforts, String? error}) r =
        await widget.state.discoverModels(
      baseUrl: _base.text.trim(),
      modelId: _modelId.text.trim(),
      apiKey: _key.text.trim(),
    );
    if (!mounted) return;
    setState(() {
      _discovering = false;
      if (r.error != null) {
        _msg = r.error!;
      } else {
        _candidates = _merge(r.efforts);
        if (_selectedEfforts.isEmpty) _selectedEfforts.addAll(r.efforts);
        _msg = '上游 ${r.models.length} 个模型：${r.models.join(' / ')}'
            '${r.efforts.isEmpty ? ' · 未声明思考档位，已列出通用档位供选择' : ' · 档位：${r.efforts.join(' / ')}'}';
      }
    });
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
        contextWindow: _manualContext(),
        contextWindowAuto: _autoContext,
        contextCompressRatio: _compressRatio,
        thinkingLevel: _levelForSave,
        thinkingBudget: int.tryParse(_thinkingBudget.text.trim()) ?? 0,
        reasoningEfforts: _effortList,
      );
      _key.clear();
      if (mounted) {
        final int effective = _effectivePreview(modelId);
        setState(() => _msg =
            '已保存（最长上下文约 ${core.ModelContextCatalog.formatTokens(effective)}，'
                '达到 ${(_compressRatio * 100).round()}% 自动压缩）');
      }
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
                    const SizedBox(height: 3),
                    Text(
                      '最长上下文 ${core.ModelContextCatalog.formatTokens(m.effectiveContextWindow)}'
                      '${m.contextWindowAuto ? '（自动识别${m.contextSourceLabel != null ? ' · ${m.contextSourceLabel}' : ' · 未命中内置表，使用兜底值'}）' : '（手动设置）'}'
                      ' · 达到 ${(m.contextCompressRatio * 100).round()}% 自动压缩',
                      style: const TextStyle(
                          fontSize: 10.5, color: AppColors.ink3),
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
                onChanged: (_) => setState(() {}),
                decoration: const InputDecoration(
                  labelText: '模型 ID',
                  hintText: 'gpt-4o-mini / deepseek-chat …',
                ),
              ),
              const SizedBox(height: 9),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: AppColors.bgSubtle,
                  borderRadius: BorderRadius.circular(9),
                  border: Border.all(color: AppColors.line),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Row(
                      children: <Widget>[
                        SizedBox(
                          width: 24,
                          height: 24,
                          child: Checkbox(
                            value: _autoContext,
                            materialTapTargetSize:
                                MaterialTapTargetSize.shrinkWrap,
                            onChanged: (bool? v) =>
                                setState(() => _autoContext = v ?? true),
                          ),
                        ),
                        const SizedBox(width: 4),
                        const Expanded(
                          child: Text(
                            '自动识别常见模型最长上下文（内置表）',
                            style: TextStyle(
                                fontSize: 11.5, color: AppColors.ink2),
                          ),
                        ),
                      ],
                    ),
                    Padding(
                      padding: const EdgeInsets.only(left: 30, bottom: 3),
                      child: Text(
                        _autoContext
                            ? '识别结果：${core.ModelContextCatalog.formatTokens(_effectivePreview(_modelId.text.trim()))}'
                                '（${core.ModelContextCatalog.matchLabel(_modelId.text.trim()) ?? '未命中，使用兜底值'}）'
                            : '使用下方手动设置的最长上下文',
                        style: const TextStyle(
                            fontSize: 10.5, color: AppColors.ink4),
                      ),
                    ),
                    const SizedBox(height: 6),
                    Row(
                      children: <Widget>[
                        Expanded(
                          child: TextField(
                            controller: _ctx,
                            enabled: !_autoContext,
                            keyboardType: TextInputType.number,
                            decoration: const InputDecoration(
                              labelText: '兜底 / 手动最长上下文（tokens）',
                              hintText: '128000',
                              isDense: true,
                              border: OutlineInputBorder(),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 9),
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(8),
                              border: Border.all(color: AppColors.lineStrong),
                            ),
                            child: DropdownButtonHideUnderline(
                              child: DropdownButton<double>(
                                value: _compressRatio,
                                isExpanded: true,
                                style: const TextStyle(
                                    fontSize: 12, color: AppColors.ink),
                                items: const <DropdownMenuItem<double>>[
                                  DropdownMenuItem(
                                      value: 0.70, child: Text('70% 阈值')),
                                  DropdownMenuItem(
                                      value: 0.75, child: Text('75% 阈值')),
                                  DropdownMenuItem(
                                      value: 0.80, child: Text('80% 阈值')),
                                ],
                                onChanged: (double? v) =>
                                    setState(() => _compressRatio = v ?? 0.75),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 5),
                    const Text(
                      '上下文占用达到最长上下文的 70%~80%（默认 75%）时自动压缩较早对话为摘要并保留最近轮次，避免超窗。',
                      style: TextStyle(fontSize: 10.5, color: AppColors.ink4),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 10),
              Row(
                children: <Widget>[
                  const Text('思考强度档位',
                      style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: AppColors.ink2)),
                  const SizedBox(width: 6),
                  Text('由上游 /models 提供，缺失时用通用档位',
                      style: TextStyle(fontSize: 10.5, color: AppColors.ink4)),
                ],
              ),
              const SizedBox(height: 6),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: _candidates.map((String e) {
                  final bool on = _selectedEfforts.contains(e);
                  return _EffortChip(
                    label: e,
                    selected: on,
                    onTap: () => setState(() {
                      if (on) {
                        _selectedEfforts.remove(e);
                      } else {
                        _selectedEfforts.add(e);
                      }
                    }),
                  );
                }).toList(),
              ),
              const SizedBox(height: 10),
              const Text('当前档位',
                  style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: AppColors.ink2)),
              const SizedBox(height: 6),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: <Widget>[
                  _EffortChip(
                    label: '默认',
                    selected: _levelForSave == 'default',
                    onTap: () => setState(() => _thinkingLevel = 'default'),
                  ),
                  ..._effortList.map((String e) => _EffortChip(
                        label: e,
                        selected: _levelForSave == e,
                        onTap: () => setState(() => _thinkingLevel = e),
                      )),
                ],
              ),
              const SizedBox(height: 8),
              const Text(
                '通过 reasoning_effort 调整思考强度；填了预算则同时发送 thinking_budget（需服务端支持，0 表示不传）。',
                style: TextStyle(fontSize: 10.5, color: AppColors.ink4),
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
                    onPressed: _discovering ? null : _discover,
                    style: OutlinedButton.styleFrom(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 11, vertical: 8),
                      minimumSize: Size.zero,
                      textStyle: const TextStyle(fontSize: 12),
                    ),
                    child: const Text('获取上游模型'),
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
                      style: const TextStyle(
                          fontSize: 11.5, color: AppColors.ink3),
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

/// 通用思考档位升级序：上游没声明时用它，避免用户手打各种奇怪名字。
const List<String> kEffortSeeds = <String>[
  'off',
  'minimal',
  'low',
  'medium',
  'high',
  'xhigh',
  'max',
  'ultra',
];

class _EffortChip extends StatelessWidget {
  final String label;
  final bool selected;
  final VoidCallback onTap;
  const _EffortChip({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 140),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: selected ? AppColors.ink : Colors.transparent,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(
              color: selected ? AppColors.ink : AppColors.lineStrong,
              width: 0.8),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 11.5,
            color: selected ? Colors.white : AppColors.ink3,
          ),
        ),
      ),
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
