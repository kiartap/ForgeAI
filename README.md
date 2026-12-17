# ForgeAI

跨平台 AI Agent 代码工具：用户提出开发需求，主控 Agent 拆解任务、制定计划，分发给多个子 Agent 执行，完成代码生成、项目分析、文件读写、命令执行、调试、测试及工程管理。

**首版支持 Windows 与 Linux（桌面 + Linux 无头网页模式），不支持 Android / iOS。**

## 架构

```
ForgeAI/
├── core/                  # 独立可复用 Dart 核心库（纯 Dart，无第三方依赖除 crypto）
│   └── lib/src/
│       ├── rpc/           # JSON-RPC 2.0 + 固定消息 Schema
│       ├── bus/           # 进程内消息总线
│       ├── agents/        # 主控 Agent / 子 Agent / 工具接口
│       ├── tasks/         # 任务模型 + 依赖调度队列 + 取消/暂停控制
│       ├── runtime/       # CancelToken / ExecutionControl（取消令牌 + 暂停检查点）
│       ├── models/        # OpenAI 兼容模型接入（流式/重试/超时/取消/持久化）
│       ├── plugins/       # 插件 manifest / 生命周期 / 工具注册中心（插件工具 + 内置工具）
│       ├── security/      # 权限策略 + ChaCha20-Poly1305 密钥安全存储 + 机器种子
│       ├── project/       # 项目管理 / symlink 安全文件仓储 / 差异与版本
│       ├── workspace/     # 工作区、代码工具、宿主内置工具（fs.* / terminal.run）
│       ├── build/         # Docker 与原生编译运行环境
│       ├── headless/      # 无头服务 / Token 鉴权 / 网页工作台（console.html）
│       ├── terminal/      # 统一终端抽象
│       └── tools/         # 脱敏日志
├── app/                   # Flutter 浅色工作台 UI（Windows / Linux 共用一套代码）
│   └── lib/src/
│       ├── theme.dart     # 设计系统（白灰分层 + 墨蓝主色）
│       ├── state/         # 应用状态（密钥持久化 / 工作区 / 内置工具 / 插件装配）
│       └── views/         # 侧栏 / 顶栏 / 会话 / 输入区 / Dock 面板 / 任务 / 状态栏
├── headless/              # 无头模式可执行入口（Dart VM）
├── plugins/example-plugin/# 最小 Dart 原生插件示例
├── scripts/               # 一键安装/更新脚本（Linux + Windows 单文件；显示命令与权限）
├── docs/                  # 架构 / 安全 / 插件 / 无头说明
└── .github/workflows/     # 打 tag 构建 Windows + Linux 并发布
```

## 一键安装（Windows / Linux）

只需下载一个安装脚本（`scripts/install.sh`，内嵌 Windows PowerShell 实现；`scripts/install.ps1` 是 Windows 薄壳入口，缺少 `install.sh` 时会自动下载）。运行后选择安装模式，脚本会自动补全环境、生成 Token、启动服务，并按公网可达性给出访问地址。

**Linux：**

```bash
bash scripts/install.sh
# 或指定模式 / 端口 / Token（非交互）
bash scripts/install.sh --mode docker --port 8787 --yes
```

**Windows（PowerShell）：**

```powershell
powershell -ExecutionPolicy Bypass -File scripts\install.ps1
# 或指定模式（WSL / Git Bash 中也可直接 bash scripts/install.sh）
powershell -ExecutionPolicy Bypass -File scripts\install.ps1 -mode native -yes
```

**安装模式（运行后菜单选择）：**

1. **Docker 模式（推荐）**：未安装 Docker 时自动安装 Docker Engine（Linux 官方脚本 get.docker.com）/ Docker Desktop（Windows winget），补全 Compose 插件，生成 `docker-compose.yml` 并拉取 `ghcr.io/kiartap/forgeai:latest`（镜像不可用时自动克隆源码本地构建）。数据挂载在 `~/ForgeAI/data` 与 `~/ForgeAI/workspace`，重建容器不丢失。
2. **原生直装（无需 Docker）**：下载 Release 中的预编译无头服务 `forgeai-headless-{linux-x64,windows-x64}` 到 `~/ForgeAI/versions/`，生成启动脚本并后台启动；若发布资源不可用，自动回退为源码运行（补全 git，下载 Dart SDK 到 `~/ForgeAI/tools`，`dart pub get` 后启动）。

**安装完成后脚本会：**

- 自动生成访问 Token（随机 48 位十六进制，权限 600 保存于 `~/ForgeAI/.env`，重复安装/更新自动复用）；
- 自动检测公网可达性：本机具备公网 IP、UPnP 映射成功或公网探测可达时给出 `http://<公网IP>:<端口>`；否则给出 `http://<内网IP>:<端口>`（同时提示公网 IP 与放行方法）；
- 在终端醒目展示访问地址与 Token，并保存到 `~/ForgeAI/访问信息.txt`（权限 600）；
- 安装前展示将执行的命令与所需权限（Linux 的 sudo / Windows 的 winget、防火墙规则），确认后才执行，`--yes` 可跳过确认。

**更新（保留数据，独立脚本）：** `scripts/update.sh`（内嵌 Windows 实现，薄壳入口 `scripts/update.ps1`）

```bash
bash scripts/update.sh            # 检查并更新到最新版本
bash scripts/update.sh --check    # 只检查版本，不做修改
bash scripts/update.sh --force    # 强制重装当前最新版本
```

- Docker 模式：`docker compose pull`（失败则同步源码并重新 `compose build`）→ `compose up -d`，`./data` 与 `./workspace` 保持不变；
- 原生模式：下载新版本 → 原子切换 `current` 软链 → 重启并做健康检查，失败自动回滚旧版本；`data/`、`workspace/`、`.env`（Token）均保留；
- 源码回退模式：`git` 拉取最新代码并更新依赖后重启。

安装目录可通过 `--home` 或环境变量 `FORGEAI_HOME` 指定（默认 `~/ForgeAI`）。数据目录固定为 `<安装目录>/data`（密钥/模型配置/Token 密文/机器种子/动态子 Agent 持久化 `agents.json`），项目文件在 `<安装目录>/workspace`。

## 核心特性

- **项目上下文注入（仓库地图 + AGENTS.md）**：每个任务派发前，主控与子 Agent 的系统提示词里都会带一段结构总览——按任务相关度排序的文件与其顶层类/函数（`RepoMapBuilder`，纯 Dart 实现，Dart / TS / JS / Python / Go / Rust / Java / Kotlin / Swift / C 系语言），以及项目根 `AGENTS.md` / `ForgeAI.md` 的规约正文。模型不再盲猜路径、盲目乱翻文件；`fs.write/create/delete` 后缓存立即失效，下一步看到的就是新结构。规约读取上限 16 KiB，仓库地图默认约 1200 token。
- **技能（Skills）**：项目内 `.forgeai/skills/<id>/SKILL.md`（YAML front matter：`name` / `description` / `enabled`）就是一份写给 Agent 的工作手册。任务派发前，启用技能的「名字 + 描述 + 正文」会随项目上下文注入主控与子 Agent 的系统提示词（总预算 6000 字，超长自动截断并指向 SKILL.md 让 Agent 自己 `fs.read`），没有描述的技能不会瞎命中。网页端「设置 → 技能」与桌面端同页可增删改、一键启停；目录跟着仓库走，可提交 git 全队共享，也能直接放别人的 `SKILL.md` 进来。API：`GET /api/skills`、`POST /api/skills/save|delete|toggle`。
- **多 Agent 协作**：主控拆解需求 → 计划校验（自动修复非法 role / 越界或环依赖 / 不存在的 `agent_id`，不合格时带问题反馈让模型重试一次）→ 任务队列按依赖调度（单飞防重入）→ 子 Agent 执行 → 结果汇总；运行中任务支持暂停/继续（检查点）、取消（中止模型请求）、重试/重新执行。
- **动态子 Agent 与上下文继承**：桌面端 / 网页端 / 无头 API 均可新建、编辑、删除子 Agent（ID、角色、职责描述、额外提示词）；新建时可选择「不继承 / 仅继承总结 / 继承完整上下文」，并展示继承来源与记忆条数；动态 Agent 及上下文/总结持久化到数据目录 `agents.json`（可用 `FORGEAI_PERSIST_AGENT_CONTEXT=0` 关闭完整上下文保存，只保存定义与总结），重启不丢，切换工作区会自动重新绑定项目 CodeTool。
- **内置常见模型最长上下文 + 自动压缩**：`ModelContextCatalog` 内置 GPT / Claude / DeepSeek / Qwen / Gemini / Kimi / GLM / Doubao / Llama / Mistral / Grok 等常见模型族的最长上下文，也支持模型名 `-32k / -128k / -1m` 后缀；模型面板与网页控制台可开启「自动识别」或手动覆盖，并选择最长上下文 70% / 75% / 80%（默认 75%）作为压缩阈值。上下文占用达到阈值时自动把较早整轮对话压缩为事实摘要（优先模型总结，失败退化本地摘要），摘要注入系统提示词并持久化到 `agents.json`，保留最近轮次；同时按模型窗口预留输出空间做安全裁剪，保证 `tool_calls` / `tool` 成对。
- **插件提示词钩子（Prompt Hooks）**：插件声明 `prompt` 权限后可注册 `system / user / plan / summary / *` 阶段钩子，按优先级追加/前置/替换提示词；报错或权限收回自动跳过。控制台与桌面 Agent 面板可查看当前钩子、阶段、优先级与最近改写轨迹，`POST /api/prompt-hooks/preview` 可在线预览钩子效果。
- **真实工具执行**：宿主内置 `fs.list/read/search/create/write/delete` 与 `terminal.run` 工具，所有角色子 Agent 通过 function calling 执行真实文件与命令操作；模型不支持 tools 时自动降级为文本协议。
- **JSON-RPC 2.0**：request / response / notification，固定 Schema；进程内走内存总线，跨进程/插件走 stdio。
- **OpenAI 兼容模型**：Base URL + API Key + 模型 ID 自定义；流式增量回调、连接测试、模型列表、全链路超时、只重试可恢复错误（408/429/5xx/网络）、请求可取消；主控与子 Agent 可各用不同模型；配置持久化且 Key 加密不写日志。
- **密钥安全**：ChaCha20-Poly1305 认证加密（RFC 8439），PBKDF2 派生密钥，随机 nonce，随机机器种子文件（600 权限），兼容旧密文只读解密。
- **项目与代码**：文件浏览/编辑/搜索/替换；修改前快照、差异展示、撤销/回退/历史版本；路径沙箱同时阻止 `../` 与符号链接逃逸。
- **浅色工作台 UI**：桌面端与网页端统一白灰分层设计，使用深墨蓝「F / 铁砧」应用图标；聊天支持 Markdown（标题/列表/加粗/行内代码/代码块）；文件树支持递归懒加载展开；文件区采用高亮/编辑切换式视图，覆盖保存统一走确认弹窗。
- **桌面端连接远程服务**：设置中可切换到远端/局域网无头服务（地址 + 访问 Token，Token 加密保存在本机），共用远端工作区的文件、模型、Agent 分配与需求执行；桌面端支持版本检查与一键更新（只替换程序目录，`~/ForgeAI` 数据不丢）；窗口标题、默认/最小尺寸与位置尺寸记忆（Linux GTK / Windows Win32 原生实现）。
- **环境自检与工具链**：宿主启动时探测 `git / curl / wget / unzip / tar / xz / file / python3 / node / npm / rg / jq / make / gcc / ffmpeg`，网页端「设置 → 环境」一眼看到缺什么、版本多少；缺失命令时 `terminal.run` 的结果里直接带 `hint`（例如「没有 unzip 就用 `python3 -m zipfile -e`」「apt-get install -y unzip」），模型不会再拿同一条命令反复撞。额外目录与数据目录 `bin/` 会插到 PATH 最前面，静态二进制丢进去即可用，不需要 root；识别到 apt / apk / dnf 时可一键安装缺失命令。Docker 镜像已内置上述常用工具（含 python3、nodejs、ripgrep、gcc），并提供 `/data/bin` 兜底。
- **Agent 自我扩展（给 AI 自己用的工具）**：内置 9 个元工具——`env.list` / `env.install` 让 Agent 自己查环境、自己装命令（apt / apk / dnf，无 root 时回落 `/data/bin`），`skill.list/read/save` 让它把摸索出的流程写成项目技能、下轮自动带上，`mcp.list/add/remove` 让它用一行命令给当前项目接一个 stdio MCP server 并立即重连，`self.status` 用来排查「我为什么干不了这件事」。这些工具受 `PermissionPolicy` 约束（读 read / 写 write / 装包 terminal），全部落在项目 `.forgeai/` 或数据目录，可查可回滚；Docker 镜像给 `forgeai` 配了免密 sudo，容器里也能真的装包。
- **截图与内嵌预览**：内置 `shot.page` 用系统 headless Chromium 截网页或项目内 `.html`，输出到 `.forgeai/shots/` 并返回一行可直接贴进回复的 Markdown；网页工作台会把回复里的 `![x](相对路径)` 渲染成真实图片（点击放大），把 `.html` 路径渲染成预览卡，点开就是沙箱 iframe（`CSP sandbox` + `frame-ancestors 'self'`，脚本能跑但读不到登录态），顶栏可切换桌面 / 平板 / 手机宽度、刷新、新窗口打开。桌面端回复内图片直接按项目根读本地文件显示，HTML 预览走系统浏览器。二进制出口 `GET /api/files/blob?path=` 支持 png/jpg/gif/webp/svg/html/pdf/mp4。
- **双编译模式**：Docker（隔离 + 资源限制）与原生（复用系统工具 + 一键安装脚本），统一返回 stdout/stderr/exitCode/状态。
- **插件系统**：manifest 声明权限，插件仅通过 JSON-RPC 桥访问宿主能力，未授权不能碰文件/网络/终端；崩溃隔离；插件工具可被模型调用。
- **计划模式（三档）**：输入框「计划」芯片可选「直接执行 / 计划后确认 / 计划后自动应用」。计划档下改文件只算 diff 不落盘，任务结束出计划卡（文件、`+/-`、可展开 diff、应用 / 放弃），应用后可一键「撤销本次」；自动档跑完直接落盘，同样保留撤销。

## 开发

```bash
# 核心库（纯 Dart）
cd core
dart pub get
dart test        # 77 tests
dart analyze     # 0 issues

# Flutter 应用（Windows / Linux 共用一套代码）
cd app
flutter pub get
flutter run -d linux      # 或 windows

# Linux 无头模式（Dart VM）
cd headless
dart pub get
dart bin/serve.dart --project-root /path/to/project
```

## 许可证

[GPL-3.0](LICENSE) · Copyright (C) 2025 kiartap <1763688570@qq.com>

项目发布版本包含本许可证全文、版权声明，并按 GPL 要求提供对应源码获取方式（见 [SECURITY.md](docs/SECURITY.md) 与仓库源码）。
<!-- ForgeAI E2E 测试通过 -->
