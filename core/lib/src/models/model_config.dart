/// OpenAI-compatible model configuration (2.3).
class ModelConfig {
  final String id; // config id, not model id
  final String baseUrl;
  final String apiKey;
  final String model;
  final double temperature;
  final int maxTokens;
  final Duration timeout;
  final int maxRetries;

  const ModelConfig({
    required this.id,
    required this.baseUrl,
    required this.apiKey,
    required this.model,
    this.temperature = 0.7,
    this.maxTokens = 4096,
    this.timeout = const Duration(seconds: 120),
    this.maxRetries = 3,
  });

  factory ModelConfig.fromJson(Map<String, Object?> json) => ModelConfig(
        id: json['id'] as String,
        baseUrl: json['base_url'] as String,
        apiKey: json['api_key'] as String? ?? '',
        model: json['model'] as String,
        temperature: (json['temperature'] as num?)?.toDouble() ?? 0.7,
        maxTokens: json['max_tokens'] as int? ?? 4096,
        timeout: Duration(seconds: json['timeout_seconds'] as int? ?? 120),
        maxRetries: json['max_retries'] as int? ?? 3,
      );

  Map<String, Object?> toJson() => {
        'id': id,
        'base_url': baseUrl,
        'model': model,
        'temperature': temperature,
        'max_tokens': maxTokens,
        'timeout_seconds': timeout.inSeconds,
        'max_retries': maxRetries,
        // api_key is intentionally NOT serialized (2.3: never written to logs/projects)
      };
}
