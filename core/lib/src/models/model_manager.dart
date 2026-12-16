/// 模型管理器：注册多套配置，主控 Agent 与不同子 Agent 可分别选用。
/// 支持配置持久化（不含明文 Key，Key 只以引用存入 SecretStore）。

import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'model_client.dart';
import 'model_config.dart';
import '../runtime/cancellation.dart';
import '../security/secret_store.dart';
import '../tools/logger.dart';

class ModelManager {
  final Map<String, ModelConfig> _configs = <String, ModelConfig>{};
  final ModelClient client;

  ModelClient get modelClient => client;

  ModelManager({ModelClient? client, SecretStoreRef? secrets})
      : client = client ??
            ModelClient(
                secrets: secrets?.store ?? _defaultSecrets(),
                logger: _defaultLogger());

  static SecretStore _defaultSecrets() {
    final Random rnd = Random.secure();
    final String seed =
        List<String>.generate(4, (_) => rnd.nextInt(1 << 32).toRadixString(16))
            .join();
    return InMemorySecretStore(machineSeed: seed);
  }

  static Logger _defaultLogger() => Logger();

  /// 便捷：保存模型配置并把 API Key 加密写入密钥库（key 引用 = model/<id>/key）。
  Future<void> configure({
    required String id,
    required String baseUrl,
    required String modelId,
    required String apiKey,
    String? name,
    double temperature = 0.2,
    int maxTokens = 8192,
    Duration timeout = const Duration(seconds: 60),
    int maxRetries = 2,
    int contextWindow = 128000,
    bool contextWindowAuto = true,
    double contextCompressRatio = 0.75,
    String thinkingLevel = 'default',
    int thinkingBudget = 0,
    List<String> availableModels = const <String>[],
    List<String> reasoningEfforts = const <String>[],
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
      contextWindow: contextWindow,
      contextWindowAuto: contextWindowAuto,
      contextCompressRatio: contextCompressRatio,
      thinkingLevel: thinkingLevel,
      thinkingBudget: thinkingBudget,
      availableModels: availableModels,
      reasoningEfforts: reasoningEfforts,
    ));
  }

  void register(ModelConfig config) => _configs[config.id] = config;

  void remove(String id) => _configs.remove(id);

  bool has(String id) => _configs.containsKey(id);

  ModelConfig? get(String id) => _configs[id];

  List<ModelConfig> get all => _configs.values.toList(growable: false);

  Future<List<RemoteModelInfo>> discoverCapabilities(String configId) async {
    final ModelConfig? cfg = _configs[configId];
    if (cfg == null) throw ModelCallException('未找到模型配置: $configId');
    return client.fetchModelCapabilities(cfg);
  }

  /// 直接补全（使用指定配置）。[onDelta] 非空时走流式并逐块回调。
  Future<String> complete(String configId, String prompt,
      {String? systemPrompt,
      List<ChatMessage>? history,
      CancelToken? cancel,
      void Function(String delta)? onDelta}) {
    final ModelConfig? cfg = _configs[configId];
    if (cfg == null) throw ModelCallException('未找到模型配置: $configId');
    return client.complete(cfg, prompt,
        systemPrompt: systemPrompt,
        history: history,
        cancel: cancel,
        onDelta: onDelta);
  }

  /// 带工具定义的补全（function calling），使用指定配置。
  Future<CompletionResult> completeWithTools(
    String configId,
    String prompt, {
    String? systemPrompt,
    List<ChatMessage>? history,
    List<Map<String, dynamic>>? tools,
    CancelToken? cancel,
  }) {
    final ModelConfig? cfg = _configs[configId];
    if (cfg == null) throw ModelCallException('未找到模型配置: $configId');
    return client.completeWithTools(
      cfg,
      prompt,
      systemPrompt: systemPrompt,
      history: history,
      tools: tools,
      cancel: cancel,
    );
  }

  /// 带工具的流式补全：思考/正文逐块回调，供子 Agent 实时上报。
  Future<CompletionResult> completeWithToolsStreaming(
    String configId,
    String prompt, {
    String? systemPrompt,
    List<ChatMessage>? history,
    List<Map<String, dynamic>>? tools,
    CancelToken? cancel,
    void Function(String delta)? onContent,
    void Function(String delta)? onReasoning,
  }) {
    final ModelConfig? cfg = _configs[configId];
    if (cfg == null) throw ModelCallException('未找到模型配置: $configId');
    return client.completeWithToolsStreaming(
      cfg,
      prompt,
      systemPrompt: systemPrompt,
      history: history,
      tools: tools,
      cancel: cancel,
      onContent: onContent,
      onReasoning: onReasoning,
    );
  }

  Stream<StreamChunk> stream(String configId, String prompt,
      {String? systemPrompt, CancelToken? cancel}) {
    final ModelConfig? cfg = _configs[configId];
    if (cfg == null) throw ModelCallException('未找到模型配置: $configId');
    return client.stream(cfg, prompt,
        systemPrompt: systemPrompt, cancel: cancel);
  }

  /// 序列化配置（只含 apiKeyRef，不含任何明文密钥）。
  String toJsonString() =>
      jsonEncode(all.map((ModelConfig c) => c.toJson()).toList());

  /// 从 JSON 恢复配置（覆盖当前内存中的配置集合）。
  void loadFromJsonString(String raw) {
    try {
      final Object? decoded = jsonDecode(raw);
      if (decoded is! List) return;
      _configs.clear();
      for (final Object? e in decoded) {
        if (e is Map) {
          final ModelConfig cfg =
              ModelConfig.fromJson(Map<String, dynamic>.from(e));
          if (cfg.id.isNotEmpty) _configs[cfg.id] = cfg;
        }
      }
    } catch (_) {
      // 配置损坏时忽略，保持现有配置。
    }
  }

  /// 从文件加载配置（不存在或损坏时静默跳过）。
  void loadFromFile(File file) {
    if (!file.existsSync()) return;
    try {
      loadFromJsonString(file.readAsStringSync());
    } catch (_) {}
  }

  /// 保存配置到文件（原子写入，不含密钥）。
  void saveToFile(File file) {
    try {
      if (!file.parent.existsSync()) file.parent.createSync(recursive: true);
      final File tmp = File('${file.path}.tmp');
      tmp.writeAsStringSync(toJsonString());
      tmp.renameSync(file.path);
    } catch (_) {}
  }
}

/// 用于向 ModelManager 注入外部 SecretStore 的轻量引用。
class SecretStoreRef {
  final SecretStore store;
  SecretStoreRef(this.store);
}
