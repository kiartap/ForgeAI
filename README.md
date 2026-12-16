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
├── scripts/               # 一键安装脚本（显示命令与权限）
├── docs/                  # 架构 / 安全 / 插件 / 无头说明
└── .github/workflows/     # 打 tag 构建 Windows + Linux 并发布
```

## 核心特性

- **多 Agent 协作**：主控拆解需求 → 任务队列按依赖调度（单飞防重入）→ 子 Agent 执行 → 结果汇总；运行中任务支持暂停/继续（检查点）、取消（中止模型请求）、重试/重新执行。
- **真实工具执行**：宿主内置 `fs.list/read/search/create/write/delete` 与 `terminal.run` 工具，所有角色子 Agent 通过 function calling 执行真实文件与命令操作；模型不支持 tools 时自动降级为文本协议。
- **JSON-RPC 2.0**：request / response / notification，固定 Schema；进程内走内存总线，跨进程/插件走 stdio。
- **OpenAI 兼容模型**：Base URL + API Key + 模型 ID 自定义；流式增量回调、连接测试、模型列表、全链路超时、只重试可恢复错误（408/429/5xx/网络）、请求可取消；主控与子 Agent 可各用不同模型；配置持久化且 Key 加密不写日志。
- **密钥安全**：ChaCha20-Poly1305 认证加密（RFC 8439），PBKDF2 派生密钥，随机 nonce，随机机器种子文件（600 权限），兼容旧密文只读解密。
- **项目与代码**：文件浏览/编辑/搜索/替换；修改前快照、差异展示、撤销/回退/历史版本；路径沙箱同时阻止 `../` 与符号链接逃逸。
- **浅色工作台 UI**：桌面端与网页端统一白灰分层设计；桌面端完整实现文件编辑/差异/历史/撤销、计划、改动、插件、模型、Agent 面板与确认弹窗。
- **双编译模式**：Docker（隔离 + 资源限制）与原生（复用系统工具 + 一键安装脚本），统一返回 stdout/stderr/exitCode/状态。
- **插件系统**：manifest 声明权限，插件仅通过 JSON-RPC 桥访问宿主能力，未授权不能碰文件/网络/终端；崩溃隔离；插件工具可被模型调用。
- **Linux 无头模式**：带访问 Token 的网页工作台，默认仅本机监听；需求异步执行（job → 轮询），内置工具与模型配置持久化。

## 开发

```bash
# 核心库（纯 Dart）
cd core
dart pub get
dart test        # 60 tests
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
