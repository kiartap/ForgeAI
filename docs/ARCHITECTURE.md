# 架构设计

## 分层

| 层 | 位置 | 职责 |
|----|------|------|
| UI 与应用层 | `app/` | Flutter 桌面 UI，任务区/对话区/文件区/终端区；仅 Windows/Linux |
| 核心库 | `core/` | 主/子 Agent、任务队列、模型、插件总线、项目、权限、构建、无头服务 |
| 适配层 | `core/lib/src/platform/`、`app/lib/src/platform/` | 隔离平台差异（shell、路径、窗口） |
| 无头入口 | `headless/` | Dart VM 进程，启动核心服务 + 网页服务 |

依赖方向单向：UI → 核心库；核心库不依赖 UI。平台差异不进入 UI。

## 多 Agent 通信

- 统一使用 JSON-RPC 2.0，区分 request / response / notification。
- 固定消息 Schema：`task_id`、`parent_task_id`、`agent_id`、`type`、`payload`、`state`、`trace`。
- `type`：plan / dispatch / result / status / error / cancel。
- `state`：pending / running / waiting / done / failed / cancelled。
- 同进程：内存消息总线（`MessageBus`），无序列化开销。
- 跨进程/插件：stdio 或本地 WebSocket，但复用同一套 JSON-RPC 消息格式。

## 执行流程

1. `MasterAgent.makePlan(requirement)` → 解析出 `Plan`（任务 + 依赖），写入 `TaskQueue`。
2. `MasterAgent.runQueue()` → 按依赖取就绪任务，按角色选择子 Agent（用户可覆盖 `roleAssignments`）。
3. `SubAgent.execute(task)` → 仅携带最小上下文，调用模型/工具，发布 result/status/error。
4. 主控汇总结果，失败任务进入重试或标记 failed，项目状态保留。

## 模型与密钥

- `ModelManager` 管理多套 `ModelConfig`，主控与各子 Agent 通过 `modelConfigId` 分别选用。
- `ModelClient` 基于 `dart:io HttpClient` 实现 OpenAI 兼容 `/chat/completions`（含 stream）与 `/models`。
- API Key 只以安全存储的引用（`apiKeyRef`）出现在配置中，`SecretStore` 加密保存；`Logger.redact` 保证日志不含凭证。

## 项目与文件

- `ProjectManager` 管理项目生命周期。
- `FileRepository.resolve` 把所有路径归一化到项目根目录或显式授权目录，`../` 逃逸被拒绝。
- 覆盖/删除/批量替换需二次确认；`VersionStore` 在修改前快照，`DiffEngine` 计算行级差异，支持撤销/回退。

## 编译环境

- `BuildEnvironment` 抽象统一 `run/stop/describe`，`BuildResult` 统一 stdout/stderr/exitCode/status。
- `DockerEnvironment`：检测 Docker 与服务状态，创建/启停/重建容器，挂载项目目录并限制内存/CPU。
- `NativeEnvironment`：探测工具路径与版本，生成安装计划（命令 + 权限），经确认后执行一键安装。

## 无头模式

- `ServerConfig` 默认 `127.0.0.1:8787`，公网绑定需显式确认。
- `TokenAuth`：Token 加密存储，支持配置/重生成、会话过期、失败锁定、频率限制；明文不进日志/命令行/URL。
- `WebServer`：静态页面 + REST API，覆盖项目/对话/计划/任务/差异/终端/日志与创建项目/提交需求/确认危险操作/取消任务/切换 Agent。
