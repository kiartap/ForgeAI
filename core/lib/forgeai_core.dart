/// ForgeAI 核心引擎 - 公共 API。
///
/// 独立可复用 Dart 库：UI 层、终端层、无头服务均依赖此库，
/// 平台差异通过适配层处理，不在 UI 中堆叠平台逻辑。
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
export 'src/agents/supervisor.dart';
export 'src/agents/tool.dart';
export 'src/agents/prompt_hooks.dart';

// Tasks
export 'src/tasks/task.dart';
export 'src/tasks/task_queue.dart';

// Models
export 'src/models/model_config.dart';
export 'src/models/context_catalog.dart';
export 'src/models/model_client.dart';
export 'src/models/model_manager.dart';

// Plugins
export 'src/plugins/agent_tool_registry.dart';
export 'src/plugins/mcp_client.dart';
export 'src/plugins/mcp_config.dart';
export 'src/plugins/manifest.dart';
export 'src/plugins/plugin.dart';
export 'src/plugins/plugin_bridge.dart';
export 'src/plugins/plugin_host.dart';
export 'src/plugins/plugin_runner.dart';

// Security
export 'src/security/permission_policy.dart';
export 'src/security/aead.dart';
export 'src/security/secret_store.dart';
export 'src/security/disk_secret_store.dart';

// Project
export 'src/project/project.dart';
export 'src/project/project_manager.dart';
export 'src/project/file_repository.dart';
export 'src/project/diff.dart';
export 'src/project/syntax_highlight.dart';
export 'src/project/repo_map.dart';
export 'src/project/skill_registry.dart';
export 'src/terminal/env_record.dart';
export 'src/terminal/toolchain.dart';
export 'src/agents/self_config_tools.dart';
export 'src/project/workspace_context.dart';

// Build
export 'src/build/build_result.dart';
export 'src/build/build_environment.dart';
export 'src/build/docker_environment.dart';
export 'src/build/native_environment.dart';

// Headless
export 'src/headless/job_reply.dart';
export 'src/headless/server_config.dart';
export 'src/headless/token_auth.dart';
export 'src/headless/web_server.dart';

// Terminal
export 'src/terminal/terminal_shell.dart';

// Workspace (coding tools backed by file repo + versions + diff)
export 'src/workspace/workspace.dart';
export 'src/workspace/code_tool.dart';
export 'src/workspace/builtin_tools.dart';
export 'src/workspace/media_tools.dart';

// Runtime (cancellation / execution control)
export 'src/runtime/cancellation.dart';
export 'src/runtime/activity_merge.dart';

// Tools & logging
export 'src/tools/logger.dart';
