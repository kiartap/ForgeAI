/// 模型配置。用户自行填写 Base URL / API Key / 模型 ID / 温度 / 最大 Token / 超时。
/// API Key 引用安全存储中的键名，绝不内联在配置文件里。
///
/// 上下文设置：
///  - [contextWindowAuto] 为 true 时按 [ModelContextCatalog] 自动识别常见模型的最长上下文；
///  - [contextWindow] 为手动/兜底窗口（自动未命中时使用，或关闭自动识别后使用）；
///  - [contextCompressRatio] 为自动压缩阈值（最长上下文的 70%~80%，默认 75%）。

import 'context_catalog.dart';

class ModelConfig {
  final String id;
  final String name;
  final String baseUrl;
  final String apiKeyRef; // 指向 SecretStore 中的键，例如 'model/openai/key'
  final String modelId;
  final double temperature;
  final int maxTokens;
  final Duration timeout;
  final int maxRetries;

  /// 模型最长上下文（tokens）；自动识别时作为未命中时的兜底值。
  final int contextWindow;

  /// 是否自动识别常见模型最长上下文。
  final bool contextWindowAuto;

  /// 上下文压缩触发阈值：占最长上下文的比例（限制在 0.70~0.80）。
  final double contextCompressRatio;

  /// 模型思考长度/强度：default（不传，模型默认）、off、low、medium、high。
  /// 通过 OpenAI 兼容的 reasoning_effort 字段发送。
  final String thinkingLevel;

  /// 思考 token 预算（0 表示不单独指定，由模型按 thinkingLevel 决定）。
  /// 非 0 时作为 thinking_budget 发送给兼容该字段的服务端。
  final int thinkingBudget;

  /// 上游 /models 返回的可用模型 ID（用于发送框模型切换）。
  final List<String> availableModels;

  /// 当前模型声明或用户配置的思考档位（不同上游可能只有 low/high，或有 xhigh/ultra）。
  final List<String> reasoningEfforts;

  static const List<String> commonReasoningEfforts = <String>[
    'minimal',
    'low',
    'medium',
    'high',
    'xhigh',
    'ultra',
    'max'
  ];

  const ModelConfig({
    required this.id,
    required this.name,
    required this.baseUrl,
    required this.apiKeyRef,
    required this.modelId,
    this.temperature = 0.2,
    this.maxTokens = 8192,
    this.timeout = const Duration(seconds: 60),
    this.maxRetries = 2,
    int contextWindow = ModelContextCatalog.defaultContextWindow,
    this.contextWindowAuto = true,
    double contextCompressRatio = 0.75,
    String thinkingLevel = 'default',
    int thinkingBudget = 0,
    this.availableModels = const <String>[],
    this.reasoningEfforts = const <String>[],
  })  : contextWindow = contextWindow <= 0
            ? ModelContextCatalog.defaultContextWindow
            : contextWindow,
        contextCompressRatio = contextCompressRatio < 0.70
            ? 0.70
            : (contextCompressRatio > 0.80 ? 0.80 : contextCompressRatio),
        thinkingLevel = thinkingLevel == '' ? 'default' : thinkingLevel,
        thinkingBudget = thinkingBudget < 0 ? 0 : thinkingBudget;

  /// 生效的思考档位列表（支持逗号/空格分隔的输入，去空、去重、保序）。
  List<String> get effortOptions {
    final Set<String> out = <String>{};
    for (final String e in reasoningEfforts) {
      for (final String part in e.split(RegExp(r'[,，\s]+'))) {
        final String t = part.trim();
        if (t.isNotEmpty) out.add(t);
      }
    }
    return out.toList(growable: false);
  }

  /// 实际生效的最长上下文（自动识别或手动指定）。
  int get effectiveContextWindow {
    if (!contextWindowAuto) return contextWindow;
    return ModelContextCatalog.resolve(modelId,
        name: name, fallback: contextWindow);
  }

  /// 自动压缩触发 token 数 = 最长上下文 × 压缩阈值（70%~80%）。
  int get compressAtTokens =>
      (effectiveContextWindow * contextCompressRatio).round();

  /// 自动识别来源说明（未知为 null）。
  String? get contextSourceLabel {
    if (!contextWindowAuto) return '手动设置';
    return ModelContextCatalog.matchLabel(modelId, name: name);
  }

  Map<String, dynamic> toJson({bool includeKeyRef = true}) => <String, dynamic>{
        'id': id,
        'name': name,
        'base_url': baseUrl,
        if (includeKeyRef) 'api_key_ref': apiKeyRef,
        'model_id': modelId,
        'temperature': temperature,
        'max_tokens': maxTokens,
        'timeout_seconds': timeout.inSeconds,
        'max_retries': maxRetries,
        'context_window': contextWindow,
        'context_window_auto': contextWindowAuto,
        'context_compress_ratio': contextCompressRatio,
        'thinking_level': thinkingLevel,
        'thinking_budget': thinkingBudget,
        'available_models': availableModels,
        'reasoning_efforts': reasoningEfforts,
        'effective_context_window': effectiveContextWindow,
        'compress_at_tokens': compressAtTokens,
      };

  factory ModelConfig.fromJson(Map<String, dynamic> json) {
    final double rawRatio =
        (json['context_compress_ratio'] as num?)?.toDouble() ?? 0.75;
    return ModelConfig(
      id: json['id'] as String? ?? '',
      name: json['name'] as String? ?? '',
      baseUrl: json['base_url'] as String? ?? '',
      apiKeyRef: json['api_key_ref'] as String? ?? '',
      modelId: json['model_id'] as String? ?? '',
      temperature: (json['temperature'] as num?)?.toDouble() ?? 0.2,
      maxTokens: (json['max_tokens'] as num?)?.toInt() ?? 8192,
      timeout:
          Duration(seconds: (json['timeout_seconds'] as num?)?.toInt() ?? 60),
      maxRetries: (json['max_retries'] as num?)?.toInt() ?? 2,
      contextWindow: (json['context_window'] as num?)?.toInt() ??
          ModelContextCatalog.defaultContextWindow,
      contextWindowAuto: json['context_window_auto'] is bool
          ? json['context_window_auto'] as bool
          : true,
      contextCompressRatio: rawRatio,
      thinkingLevel: json['thinking_level'] as String? ?? 'default',
      thinkingBudget: (json['thinking_budget'] as num?)?.toInt() ?? 0,
      availableModels: (json['available_models'] as List?)
              ?.map((dynamic e) => e.toString())
              .toList() ??
          const <String>[],
      reasoningEfforts: (json['reasoning_efforts'] as List?)
              ?.map((dynamic e) => e.toString())
              .toList() ??
          const <String>[],
    );
  }

  ModelConfig copyWith({
    String? name,
    String? baseUrl,
    String? apiKeyRef,
    String? modelId,
    double? temperature,
    int? maxTokens,
    Duration? timeout,
    int? maxRetries,
    int? contextWindow,
    bool? contextWindowAuto,
    double? contextCompressRatio,
    String? thinkingLevel,
    int? thinkingBudget,
    List<String>? availableModels,
    List<String>? reasoningEfforts,
  }) =>
      ModelConfig(
        id: id,
        name: name ?? this.name,
        baseUrl: baseUrl ?? this.baseUrl,
        apiKeyRef: apiKeyRef ?? this.apiKeyRef,
        modelId: modelId ?? this.modelId,
        temperature: temperature ?? this.temperature,
        maxTokens: maxTokens ?? this.maxTokens,
        timeout: timeout ?? this.timeout,
        maxRetries: maxRetries ?? this.maxRetries,
        contextWindow: contextWindow ?? this.contextWindow,
        contextWindowAuto: contextWindowAuto ?? this.contextWindowAuto,
        contextCompressRatio: contextCompressRatio ?? this.contextCompressRatio,
        thinkingLevel: thinkingLevel ?? this.thinkingLevel,
        thinkingBudget: thinkingBudget ?? this.thinkingBudget,
        availableModels: availableModels ?? this.availableModels,
        reasoningEfforts: reasoningEfforts ?? this.reasoningEfforts,
      );
}
