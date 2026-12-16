# Linux 无头模式

无头模式不依赖桌面环境，启动后运行核心服务、任务系统与网页工作台，通过浏览器访问。网页控制台为浅色三栏工作台：左侧栏（导航/工作区）、中间会话区（对话 + 输入区 + 状态）、右侧 Dock（文件 / 计划 / 改动 / 插件 / 模型 / Agent）。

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
- `GET/POST /api/agents`：子 Agent 列表与角色分配覆盖。
- `/api/plugins*`、`/api/tools`：插件安装/授权/加载/禁用/卸载与已注册工具（内置 + 插件）。

## 安全默认

- 默认只监听 `127.0.0.1`，不暴露到公网。
- 支持 HTTPS（`--https --cert <pem> --key <pem>`）与反向代理（`--reverse-proxy-header X-Forwarded-For`）。
- Token 不进命令行参数（可用环境变量 `FORGEAI_ACCESS_TOKEN`）、URL 或普通日志；明文仅在生成时展示一次。
- 防暴力：按来源失败锁定、全局兜底、会话过期、按来源令牌桶限流。
- 覆盖/删除的文件确认令牌为密码学随机数，2 分钟过期。
