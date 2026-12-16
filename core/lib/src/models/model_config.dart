/// 模型配置。用户自行填写 Base URL / API Key / 模型 ID / 温度 / 最大 Token / 超时。
/// API Key 引用安全存储中的键名，绝不内联在配置文件里。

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

  /// 模型上下文窗口（token），用于裁剪 Agent 继承上下文、避免超窗。
  final int contextWindow;

  const ModelConfig({
    required this.id,
    required this.name,
    required this.baseUrl,
    required this.apiKeyRef,
    required this.modelId,
    this.temperature = 0.2,
    this.maxTokens = 4096,
    this.timeout = const Duration(seconds: 60),
    this.maxRetries = 2,
    this.contextWindow = 128000,
  });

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
      };

  factory ModelConfig.fromJson(Map<String, dynamic> json) => ModelConfig(
        id: json['id'] as String? ?? '',
        name: json['name'] as String? ?? '',
        baseUrl: json['base_url'] as String? ?? '',
        apiKeyRef: json['api_key_ref'] as String? ?? '',
        modelId: json['model_id'] as String? ?? '',
        temperature: (json['temperature'] as num?)?.toDouble() ?? 0.2,
        maxTokens: (json['max_tokens'] as num?)?.toInt() ?? 4096,
        timeout: Duration(seconds: (json['timeout_seconds'] as num?)?.toInt() ?? 60),
        maxRetries: (json['max_retries'] as num?)?.toInt() ?? 2,
        contextWindow: (json['context_window'] as num?)?.toInt() ?? 128000,
      );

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
      );
}
