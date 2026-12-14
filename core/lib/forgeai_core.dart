/// ForgeAI core engine - public API surface.
library forgeai_core;

// RPC
export 'src/rpc/json_rpc.dart';
export 'src/rpc/message_schema.dart';

// Bus
export 'src/bus/message_bus.dart';

// Agents
export 'src/agents/agent.dart';
export 'src/agents/sub_agent.dart';
export 'src/agents/master_agent.dart';
export 'src/agents/tool.dart';

// Tasks
export 'src/tasks/task.dart';
export 'src/tasks/task_queue.dart';

// Models
export 'src/models/model_config.dart';
export 'src/models/model_client.dart';
export 'src/models/model_manager.dart';

// Plugins
export 'src/plugins/manifest.dart';
export 'src/plugins/plugin.dart';
export 'src/plugins/plugin_bridge.dart';

// Security
export 'src/security/permission_policy.dart';
export 'src/security/secret_store.dart';

// Terminal
export 'src/terminal/terminal_shell.dart';

// Tools & logging
export 'src/tools/builtin_tools.dart';
export 'src/tools/logger.dart';