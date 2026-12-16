/// 常见模型最长上下文内置表。
///
/// 用途：用户只填模型 ID（如 `gpt-4o`、`deepseek-chat`、`claude-sonnet-4`）时，
/// 自动识别该模型的最长上下文窗口（tokens），用于上下文占用统计与自动压缩；
/// 用户也可以在设置中关闭自动识别并手动指定，或覆盖自动识别结果。
///
/// 说明：各平台同名模型的上下文可能因版本/部署方式不同而有差异，这里采用
/// 官方文档常见的默认值作为保守估计；遇到带 `-32k / -128k / -1m` 等后缀的
/// 模型名时会优先按后缀解析。

class ModelContextEntry {
  final String family;
  final String pattern;
  final int contextWindow;
  final String note;

  const ModelContextEntry({
    required this.family,
    required this.pattern,
    required this.contextWindow,
    this.note = '',
  });
}

class ModelContextCatalog {
  static const int defaultContextWindow = 128000;

  /// 按优先级从具体到通用排列（先匹配更具体的模型名）。
  static const List<ModelContextEntry> entries = <ModelContextEntry>[
    // Google Gemini
    ModelContextEntry(
        family: 'Gemini 2.5',
        pattern: r'gemini[-_ ]?2\.5',
        contextWindow: 1048576),
    ModelContextEntry(
        family: 'Gemini 1.5 / 2.0',
        pattern: r'gemini[-_ ]?(1\.5|2\.0|2-)',
        contextWindow: 1000000),
    ModelContextEntry(
        family: 'Gemini', pattern: r'gemini', contextWindow: 1000000),

    // Anthropic Claude
    ModelContextEntry(
        family: 'Claude 2', pattern: r'claude[-_ ]?2', contextWindow: 100000),
    ModelContextEntry(
        family: 'Claude 3/4', pattern: r'claude', contextWindow: 200000),

    // OpenAI
    ModelContextEntry(
        family: 'GPT-4.1', pattern: r'gpt[-_ ]?4\.1', contextWindow: 1047576),
    ModelContextEntry(
        family: 'GPT-5', pattern: r'gpt[-_ ]?5', contextWindow: 400000),
    ModelContextEntry(
        family: 'GPT-4o',
        pattern: r'gpt[-_ ]?4o|chatgpt[-_ ]?4o',
        contextWindow: 128000),
    ModelContextEntry(
        family: 'GPT-4 Turbo',
        pattern: r'gpt[-_ ]?4[-_ ]?(turbo|vision)',
        contextWindow: 128000),
    ModelContextEntry(
        family: 'OpenAI o1/o3/o4',
        pattern: r'(^|[^a-z0-9])(o1|o3|o4)([-_ ]|$)',
        contextWindow: 200000),
    ModelContextEntry(
        family: 'GPT-3.5', pattern: r'gpt[-_ ]?3\.5', contextWindow: 16385),
    ModelContextEntry(
        family: 'GPT-4 (legacy)', pattern: r'gpt[-_ ]?4', contextWindow: 8192),
    ModelContextEntry(
        family: 'GPT-3', pattern: r'gpt[-_ ]?3', contextWindow: 4096),

    // DeepSeek
    ModelContextEntry(
        family: 'DeepSeek', pattern: r'deepseek', contextWindow: 128000),

    // 通义千问 Qwen
    ModelContextEntry(
        family: 'Qwen Long',
        pattern: r'qwen[-_ ]?long',
        contextWindow: 1000000),
    ModelContextEntry(
        family: 'Qwen Plus/Max/Turbo/Qwen3',
        pattern: r'qwen[-_ ]?(plus|max|turbo)|qwen3',
        contextWindow: 131072),
    ModelContextEntry(family: 'Qwen', pattern: r'qwen', contextWindow: 32768),

    // Moonshot / Kimi
    ModelContextEntry(
        family: 'Kimi K2.5',
        pattern: r'kimi[-_ ]?k2\.5',
        contextWindow: 256000),
    ModelContextEntry(
        family: 'Moonshot / Kimi',
        pattern: r'moonshot|kimi',
        contextWindow: 128000),

    // 智谱 GLM
    ModelContextEntry(
        family: 'GLM 4+',
        pattern: r'glm[-_ ]?4(\.5|\.6|[-_ ]?(plus|air|flash|long))?',
        contextWindow: 128000),
    ModelContextEntry(family: 'GLM', pattern: r'glm', contextWindow: 128000),

    // 字节豆包 Doubao
    ModelContextEntry(
        family: 'Doubao Seed',
        pattern: r'doubao[-_ ]?seed',
        contextWindow: 256000),
    ModelContextEntry(
        family: 'Doubao', pattern: r'doubao', contextWindow: 128000),

    // Meta Llama
    ModelContextEntry(
        family: 'Llama 4', pattern: r'llama[-_ ]?4', contextWindow: 1048576),
    ModelContextEntry(
        family: 'Llama 3.1/3.2/3.3',
        pattern: r'llama[-_ ]?3\.[123]',
        contextWindow: 128000),
    ModelContextEntry(
        family: 'Llama 3', pattern: r'llama[-_ ]?3', contextWindow: 8192),
    ModelContextEntry(
        family: 'Llama 2', pattern: r'llama[-_ ]?2', contextWindow: 4096),

    // Mistral
    ModelContextEntry(
        family: 'Codestral', pattern: r'codestral', contextWindow: 256000),
    ModelContextEntry(
        family: 'Mistral Large',
        pattern: r'mistral[-_ ]?large',
        contextWindow: 128000),
    ModelContextEntry(
        family: 'Mistral', pattern: r'mistral', contextWindow: 32768),

    // xAI Grok
    ModelContextEntry(
        family: 'Grok 4', pattern: r'grok[-_ ]?4', contextWindow: 256000),
    ModelContextEntry(family: 'Grok', pattern: r'grok', contextWindow: 131072),

    // 其他常见
    ModelContextEntry(
        family: 'MiniMax', pattern: r'minimax', contextWindow: 204800),
    ModelContextEntry(
        family: 'ERNIE', pattern: r'ernie', contextWindow: 128000),
    ModelContextEntry(
        family: 'Yi',
        pattern: r'(^|[^a-z0-9])yi([-_ ]|$)',
        contextWindow: 200000),
    ModelContextEntry(
        family: 'Command R', pattern: r'command[-_ ]?r', contextWindow: 128000),
  ];

  static ModelContextEntry? _matchEntry(String text) {
    for (final ModelContextEntry e in entries) {
      if (RegExp(e.pattern, caseSensitive: false).hasMatch(text)) {
        return e;
      }
    }
    return null;
  }

  /// 从模型名中的 `-32k / -64k / -128k / -1m` 后缀解析上下文大小。
  static int? _parseSuffix(String modelId) {
    final RegExpMatch? m = RegExp(
      r'(?:^|[-_/ ])(\d+(?:\.\d+)?)\s*([km])(?:$|[-_/ ])',
      caseSensitive: false,
    ).firstMatch(modelId.trim());
    if (m == null) return null;
    final double num = double.tryParse(m.group(1) ?? '') ?? 0;
    if (num <= 0) return null;
    final String unit = (m.group(2) ?? 'k').toLowerCase();
    final int base = unit == 'm' ? 1024 : 1;
    final double tokens = num * base * 1024;
    if (tokens < 1024) return null;
    return tokens.round();
  }

  /// 解析模型最长上下文；无法识别时返回 [fallback]（默认 128000）。
  static int resolve(String modelId,
      {String? name, int fallback = defaultContextWindow}) {
    final String id = modelId.trim().toLowerCase();
    final String displayName = (name ?? '').trim().toLowerCase();
    final String combined = '$id $displayName'.trim();
    if (combined.isEmpty) return fallback > 0 ? fallback : defaultContextWindow;

    // 1. 模型名明确带 -32k / -128k / -1m 后缀时最可信。
    final int? suffix = _parseSuffix(id);
    if (suffix != null) return suffix;

    // 2. 具体模型族（避免 gpt-4o-mini 被 gpt-4 误命中）。
    final ModelContextEntry? entry = _matchEntry(combined);
    if (entry != null) return entry.contextWindow;

    return fallback > 0 ? fallback : defaultContextWindow;
  }

  /// 是否命中内置表或后缀解析（用于设置界面展示"自动识别"）。
  static bool isKnown(String modelId, {String? name}) {
    final String combined =
        '${modelId.trim().toLowerCase()} ${(name ?? '').trim().toLowerCase()}'
            .trim();
    if (combined.isEmpty) return false;
    return _parseSuffix(modelId.trim().toLowerCase()) != null ||
        _matchEntry(combined) != null;
  }

  /// 命中说明（如 "GPT-4o" / "-128k 后缀"），未知返回 null。
  static String? matchLabel(String modelId, {String? name}) {
    final String id = modelId.trim().toLowerCase();
    final String combined = '$id ${(name ?? '').trim().toLowerCase()}'.trim();
    if (combined.isEmpty) return null;
    final int? suffix = _parseSuffix(id);
    if (suffix != null) return '模型名后缀';
    final ModelContextEntry? entry = _matchEntry(combined);
    if (entry != null) return entry.family;
    return null;
  }

  /// 供 UI 展示的常见模型族摘要列表。
  static List<Map<String, dynamic>> get commonFamilies => entries
      .map((ModelContextEntry e) => <String, dynamic>{
            'family': e.family,
            'context_window': e.contextWindow,
            'note': e.note,
          })
      .toList(growable: false);

  static String formatTokens(int tokens) {
    if (tokens >= 1000000) {
      final double v = tokens / 1000000;
      return '${v == v.roundToDouble() ? v.round() : v.toStringAsFixed(1)}M';
    }
    if (tokens >= 1000) {
      final double v = tokens / 1000;
      return '${v == v.roundToDouble() ? v.round() : v.toStringAsFixed(0)}K';
    }
    return '$tokens';
  }
}
