import 'model_client.dart';
import 'model_config.dart';

/// Holds multiple model configurations (2.3: master and each sub agent can
/// use different models).
class ModelManager {
  final Map<String, ModelConfig> _configs = {};
  final Map<String, ModelClient> _clients = {};

  void addConfig(ModelConfig config) {
    _configs[config.id] = config;
    _clients.remove(config.id);
  }

  void removeConfig(String id) {
    _configs.remove(id);
    _clients.remove(id)?.close();
  }

  ModelConfig? config(String id) => _configs[id];

  List<ModelConfig> get all => _configs.values.toList();

  ModelClient client(String id) {
    final c = _configs[id];
    if (c == null) throw StateError('unknown model config: $id');
    return _clients.putIfAbsent(id, () => ModelClient(c));
  }

  void dispose() {
    for (final c in _clients.values) {
      c.close();
    }
    _clients.clear();
  }
}