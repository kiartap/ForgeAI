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

  void register(ModelConfig config) => _configs[config.id] = config;

  void remove(String id) => _configs.remove(id);

  bool has(String id) => _configs.containsKey(id);

  ModelConfig? get(String id) => _configs[id];

  List<ModelConfig> get all => _configs.values.toList(growable: false);

  /// 直接补全（使用指定配置）。
  Future<String> complete(String configId, String prompt) {
    final ModelConfig? cfg = _configs[configId];
    if (cfg == null) throw ModelCallException('未找到模型配置: $configId');
    return client.complete(cfg, prompt);
  }
}

/// 用于向 ModelManager 注入外部 SecretStore 的轻量引用。
class SecretStoreRef {
  final SecretStore store;
  SecretStoreRef(this.store);
}
