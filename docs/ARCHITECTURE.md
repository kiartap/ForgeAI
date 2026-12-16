# 架构设计

## 分层

| 层 | 位置 | 职责 |
|----|------|------|
| UI 与应用层 | `app/` | Flutter 浅色工作台 UI（侧栏 / 会话 / 右侧 Dock / 状态栏），仅 Windows/Linux |
| 核心库 | `core/` | 主/子 Agent、任务队列、模型、工具注册中心、插件总线、项目、权限、构建、无头服务 |
| 平台适配 | `app/lib/src/platform/` | 桌面端隔离平台差异（默认目录、shell 命令、无头能力探测） |
| 无头入口 | `headless/` | Dart VM 进程，启动核心服务 + 网页工作台 |

依赖方向单向：UI → 核心库；核心库不依赖 Flutter UI，也不依赖 `dart:ui`。

## 多 Agent 通信

- 统一使用 JSON-RPC 2.0，区分 request / response / notification。
- 固定消息 Schema：`task_id`、`parent_task_id`、`agent_id`、`type`、`payload`、`state`、`trace`。
- `type`：plan / dispatch / result / status / error / cancel。
- `state`：pending / running / waiting / done / failed / cancelled。
- 同进程：内存消息总线（`MessageBus`），无序列化开销。
- 跨进程/插件：stdio JSON-RPC，复用同一套消息格式。

## 执行流程

1. `MasterAgent.makePlan(requirement)` → 解析出 `Plan`（任务 + 依赖），写入 `TaskQueue`。
2. `MasterAgent.runQueue()` → 单飞调度循环（同一时刻仅一个执行循环，重复调用返回同一 Future），按依赖取就绪任务，按角色选择子 Agent（用户可覆盖 `roleAssignments`）。
3. `SubAgent.execute(task, control: task.control)`：
   - 有模型配置且工具注册中心非空时，把内置工具 + 插件工具以 OpenAI function calling 形式提交，支持多轮工具调用回路（模型不支持 tools 时降级为文本协议 `<<<TOOL:{...}>>>`）；
   - 无工具时走普通补全，支持流式增量回调；
   - 代码角色额外可通过 `CodeTool` 把文本文件块落盘（自动版本快照）；
   - 未配置模型且无可用本地工具时明确返回失败，不会空转返回成功。
4. 主控汇总结果，失败任务按 `maxRetries` 重试，取消任务标记 cancelled。

## 任务控制（真取消 / 暂停）

- 每个 `Task` 持有 `ExecutionControl`：`CancelToken` + 暂停检查点。
- 子 Agent 在每轮模型调用前、每次工具调用前 `await control.checkpoint()`：
  暂停时阻塞等待继续，取消时抛出 `OperationCancelledException` 并向上返回 cancelled。
- `CancelToken` 注册回调可中止进行中的 HTTP 请求（`HttpClientRequest.abort` + 关闭客户端）。
- 任务队列单飞锁避免重复触发 `runQueue` 导致并发调度。

## 模型与密钥

- `ModelManager` 管理多套 `ModelConfig`，可持久化到 `models.json`（只存 `apiKeyRef`）。
- `ModelClient` 基于 `dart:io HttpClient`：
  - 连接、响应头、响应体读取均受 `timeout` 约束；
  - 仅重试可恢复错误（网络 / 超时 / 408 / 429 / 5xx），4xx 立即失败；
  - 支持 `CancelToken` 取消；
  - `complete` 可传 `onDelta` 走流式；`completeWithTools` 支持 function calling；`stream()` 返回 `StreamChunk`。
- `SecretStore` 使用 ChaCha20-Poly1305（RFC 8439）认证加密，密钥由 PBKDF2-HMAC-SHA256(machineSeed) 派生；随机 nonce，每次密文不同；兼容读取旧 v1 XOR 密文。
- 机器种子优先 `FORGEAI_MACHINE_SEED`，否则在数据目录生成随机 `machine.seed`（600 权限），无写死的默认种子。
- `Logger.redact` 过滤凭证，日志不含 API Key / Token。

## 项目与文件

- `ProjectManager` 管理项目生命周期。
- `FileRepository` 双重大门：词法归一化（拒绝 `../`）+ 逐段解析符号链接的真实路径校验（拒绝项目内 symlink 指向外部）。
- 覆盖/删除/批量替换需二次确认；`VersionStore` 在修改前快照，`DiffEngine` 计算行级差异，支持撤销/回退。

## 内置工具（宿主）

`registerBuiltinTools(registry, workspace: ..., policy: ...)` 注册以下工具，所有角色子 Agent 共享：
`fs.list`、`fs.read`、`fs.search`、`fs.create`、`fs.write`、`fs.delete`、`terminal.run`。
均受 `PermissionPolicy` 约束；`terminal.run` 支持超时（1–600s）、取消、输出截断。

## 编译环境

- `BuildEnvironment` 抽象统一 `run/stop/describe`，`BuildResult` 统一 stdout/stderr/exitCode/status。
- `DockerEnvironment`：检测 Docker 与服务状态，创建/启停/重建容器，挂载项目目录并限制内存/CPU。
- `NativeEnvironment`：探测工具路径与版本，生成安装计划（命令 + 权限），经确认后执行一键安装。

## 无头模式

- `ServerConfig` 默认 `127.0.0.1:8787`，公网绑定需显式确认。
- `TokenAuth`：Token 加密存储；按来源（IP）失败锁定 + 全局兜底；按来源令牌桶限流；常量时间比较；会话 TTL。
- `WebServer`：静态页面 + REST API。
  - 需求提交为异步任务：`POST /api/requirement` 立即返回 202 + `job_id`，后台执行；
    `GET /api/jobs` / `GET /api/job?id=` 查询计划、任务状态与结果（`sync: true` 保留同步兼容）。
  - 覆盖/删除确认令牌为密码学随机数（24 字节），2 分钟过期，最多 100 条待确认操作。
  - HTTPS 下 Cookie 自动加 `Secure`。
