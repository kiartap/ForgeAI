# Linux 无头模式

无头模式不依赖桌面环境，启动后运行核心服务、任务系统与网页工作台，通过浏览器访问。网页控制台为浅色三栏工作台：左侧栏（导航/工作区）、中间会话区（对话 + 输入区 + 状态）、右侧 Dock（文件 / 计划 / 改动 / 插件 / 模型 / Agent）。

## 一键安装 / 更新（Linux 与 Windows）

推荐使用仓库 `scripts/` 下的单文件脚本，无需手动准备 Dart/Docker 环境：

```bash
# Linux：运行后选择 Docker 模式或原生直装
bash scripts/install.sh

# Windows：PowerShell 薄壳（内嵌实现位于 install.sh；同目录缺失时会自动从仓库下载）
powershell -ExecutionPolicy Bypass -File scripts\install.ps1
```

常用参数：`--mode docker|native`、`--port <端口>`、`--token <Token>`、`--home <安装目录>`、`--public`（强制按公网地址展示）、`--no-upnp`、`--yes`（跳过确认）。

- **Docker 模式**：自动安装/启动 Docker 与 Compose，生成 `docker-compose.yml`，拉取 `ghcr.io/kiartap/forgeai:latest`（失败时克隆源码本地构建），挂载 `./data` 与 `./workspace`。
- **原生直装**：下载 Release 预编译无头服务（`forgeai-headless-linux-x64.tar.gz` / `forgeai-headless-windows-x64.zip`）到 `<安装目录>/versions/`，写入 `start.sh`（Windows 为 `start.ps1`/`start.cmd`、`stop.ps1`）并后台启动；发布资源不可用时回退为源码运行（安装 git + Dart SDK）。
- **地址与 Token**：安装时生成随机 Token（保存于 `<安装目录>/.env`，权限 600，重复安装/更新复用）；启动后检测公网 IP 与端口可达性（本机公网 IP / UPnP / 公网探测），有公网则输出公网地址，否则输出内网地址；终端展示并写入 `<安装目录>/访问信息.txt`。
- **数据持久化**：`<安装目录>/data`（机器种子、密钥、Token 密文、models.json）与 `<安装目录>/workspace`（项目文件）独立于程序版本，更新不丢失。
- **更新**：运行 `scripts/update.sh`（Windows：`scripts\update.ps1`）。Docker 模式拉取/构建新镜像并重建容器；原生模式下载新版本原子切换并健康检查，失败自动回滚；支持 `--check`、`--force`。
- **环境变量**：`FORGEAI_HOME`（安装目录）、`FORGEAI_REPO`（默认 `kiartap/ForgeAI`）、`FORGEAI_ASSET_BASE`（发布资源镜像前缀）、`FORGEAI_RELEASE_TAG`（指定版本号）。

## 启动

```bash
cd headless
dart pub get
FORGEAI_ACCESS_TOKEN=<你的Token> dart bin/serve.dart --project-root /path/to/project
```

也可用 `--token <token>` 首次配置 Token（不推荐放命令行历史）。首次启动若未配置 Token，程序会随机生成并加密保存；建议通过环境变量 `FORGEAI_MACHINE_SEED` 指定机器种子（未指定时在数据目录自动生成随机 `machine.seed`，600 权限）。

查看访问地址与运行状态：

```bash
dart bin/serve.dart --status
```

## 访问

1. 浏览器打开程序输出的访问地址（默认 `http://127.0.0.1:8787`）。
2. 输入访问 Token 完成登录。
3. 登录后可使用：文件树浏览/编辑/差异/历史/撤销、提交需求（异步任务）、计划与任务进度、改动记录、插件与工具管理、模型配置与连接测试、Agent 分配、取消任务。

## 服务管理

- 启动：`dart bin/serve.dart --project-root <dir>`
- 停止：`dart bin/serve.dart --stop`（读取数据目录 pid 文件发送 SIGTERM）
- 查看状态：`dart bin/serve.dart --status`
- 重新生成 Token：`dart bin/serve.dart --regen-token`
- 配置监听地址：`--host <addr> --port <port>`（绑定 `0.0.0.0` 需 `--confirm-lan` 显式确认）
- 网页资源：`--web-root <dir>`（默认查找仓库内 `core/lib/src/headless/console.html`）

## API 摘要

- `POST /api/requirement`：提交需求，立即返回 `202 {job_id}` 并在后台执行；`sync: true` 时同步等待完整结果（兼容旧客户端）。同一时刻只允许一个执行中的需求，重复提交返回 `409 job_in_progress`。
- `GET /api/jobs` / `GET /api/job?id=<job_id>`：查询任务状态、计划、结果与子任务状态；网页端每 1.2s 轮询更新。
- `POST /api/cancel`：取消当前队列中全部任务（中止进行中的模型请求/命令）。
- `GET /api/files/*`、`POST /api/files/*`：列表/读取/写入/新建/重命名/删除/搜索/差异/历史/撤销/回退。
- `GET/POST /api/models`、`POST /api/models/test`：模型配置（Key 加密存储）与连接测试；配置持久化到数据目录 `models.json`。
- `GET /api/agents`：子 Agent 列表（含继承来源/模式、记忆条数、总结、`builtin`）与角色分配覆盖。
- `POST /api/agents`：支持三类动作：
  - `{"action":"create","id":"sub-api","role":"code","description":"...","custom_prompt":"...","inherit_mode":"none|summary|full","inherit_from":"sub-code"}` 新建动态子 Agent；
  - `{"action":"update","id":"sub-api","description":"...","custom_prompt":"..."}` 编辑现有子 Agent（保留上下文与总结）；
  - `{"action":"delete","id":"sub-api"}` 删除动态子 Agent（至少保留一个）；
  - 兼容旧的角色分配：`{"role":"code","agent_id":"sub-api"}`。
- `GET /api/prompt-hooks`：当前插件提示词钩子（阶段/优先级）与最近 50 条执行轨迹。
- `POST /api/prompt-hooks/preview`：`{stage, prompt, context?}` 在不执行任务的情况下应用钩子，返回原始/改写结果与轨迹。
- `POST /api/prompt-hooks/clear`：清空钩子调试轨迹。
- 动态子 Agent 持久化到数据目录 `agents.json`（定义、继承关系、总结；默认含完整上下文，设置 `FORGEAI_PERSIST_AGENT_CONTEXT=0` 可关闭）；重启后自动恢复。
- 模型配置 `POST /api/models` 支持上下文参数：
  - `context_window_auto`（默认 `true`）：按内置常见模型表自动识别最长上下文（也支持 `-32k/-128k/-1m` 后缀）；
  - `context_window`：手动/兜底最长上下文（默认 128000）；
  - `context_compress_ratio`：自动压缩阈值，限制在 `0.70~0.80`（默认 `0.75`），达到最长上下文的该比例时自动压缩较早上下文为摘要。
  - `GET /api/models` 返回 `effective_context_window` 与 `compress_at_tokens` 便于前端展示。
- `/api/plugins*`、`/api/tools`：插件安装/授权/加载/禁用/卸载与已注册工具（内置 + 插件）。

## 安全默认

- 默认只监听 `127.0.0.1`，不暴露到公网。
- 支持 HTTPS（`--https --cert <pem> --key <pem>`）与反向代理（`--reverse-proxy-header X-Forwarded-For`）。
- Token 不进命令行参数（可用环境变量 `FORGEAI_ACCESS_TOKEN`）、URL 或普通日志；明文仅在生成时展示一次。
- 防暴力：按来源失败锁定、全局兜底、会话过期、按来源令牌桶限流。
- 覆盖/删除的文件确认令牌为密码学随机数，2 分钟过期。
