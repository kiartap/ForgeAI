/// 模型管理器：注册多套配置，主控 Agent 与不同子 Agent 可分别选用。

import 'model_client.dart';
import 'model_config.dart';
import '../security/secret_store.dart';
import '../tools/logger.dart';

class ModelManager {
  final Map<String, ModelConfig> _configs = <String, ModelConfig>{};
  final ModelClient client;

  ModelClient get modelClient => client;

  ModelManager({ModelClient? client, SecretStoreRef? secrets})
      : client = client ?? ModelClient(secrets: secrets?.store ?? _defaultSecrets(), logger: _defaultLogger());

  static SecretStore _defaultSecrets() => InMemorySecretStore(machineSeed: 'forgeai');

  static Logger _defaultLogger() => Logger();

  /// 便捷：保存模型配置并把 API Key 加密写入密钥库（key 引用 = model/<id>/key）。
  Future<void> configure({
    required String id,
    required String baseUrl,
    required String modelId,
    required String apiKey,
    String? name,
    double temperature = 0.2,
    int maxTokens = 4096,
    Duration timeout = const Duration(seconds: 60),
    int maxRetries = 2,
  }) async {
    final String keyRef = 'model/$id/key';
    if (apiKey.isNotEmpty) {
      await client.secrets.setEncrypted(keyRef, apiKey);
    }
    register(ModelConfig(
      id: id,
      name: name ?? id,
      baseUrl: baseUrl,
      apiKeyRef: keyRef,
      modelId: modelId,
      temperature: temperature,
      maxTokens: maxTokens,
      timeout: timeout,
      maxRetries: maxRetries,
    ));
  }

  void register(ModelConfig config) => _configs[config.id] = config;

  void remove(String id) => _configs.remove(id);

  bool has(String id) => _configs.containsKey(id);

  ModelConfig? get(String id) => _configs[id];

  List<ModelConfig> get all => _configs.values.toList(growable: false);

  /// 直接补全（使用指定配置）。
  Future<String> complete(String configId, String prompt, {String? systemPrompt}) {
    final ModelConfig? cfg = _configs[configId];
    if (cfg == null) throw ModelCallException('未找到模型配置: $configId');
    return client.complete(cfg, prompt, systemPrompt: systemPrompt);
  }

  /// 带工具定义的补全（function calling），使用指定配置。
  Future<CompletionResult> completeWithTools(
    String configId,
    String prompt, {
    String? systemPrompt,
    List<ChatMessage>? history,
    List<Map<String, dynamic>>? tools,
  }) {
    final ModelConfig? cfg = _configs[configId];
    if (cfg == null) throw ModelCallException('未找到模型配置: $configId');
    return client.completeWithTools(
      cfg,
      prompt,
      systemPrompt: systemPrompt,
      history: history,
      tools: tools,
    );
  }

  Stream<StreamChunk> stream(String configId, String prompt, {String? systemPrompt}) {
    final ModelConfig? cfg = _configs[configId];
    if (cfg == null) throw ModelCallException('未找到模型配置: $configId');
    return client.stream(cfg, prompt, systemPrompt: systemPrompt);
  }
}

/// 用于向 ModelManager 注入外部 SecretStore 的轻量引用。
class SecretStoreRef {
  final SecretStore store;
  SecretStoreRef(this.store);
}
