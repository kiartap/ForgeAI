# ForgeAI

跨平台 AI Agent 代码工具：用户提出开发需求，主控 Agent 拆解任务、制定计划，分发给多个子 Agent 执行，完成代码生成、项目分析、文件读写、命令执行、调试、测试及工程管理。

**首版支持 Windows 与 Linux（桌面 + Linux 无头网页模式），不支持 Android / iOS。**

## 架构

```
ForgeAI/
├── core/                  # 独立可复用 Dart 核心库
│   └── lib/src/
│       ├── rpc/           # JSON-RPC 2.0 + 固定消息 Schema
│       ├── bus/           # 进程内消息总线
│       ├── agents/        # 主控 Agent / 子 Agent / 工具接口
│       ├── tasks/         # 任务模型 + 依赖调度队列
│       ├── models/        # OpenAI 兼容模型接入（流式 + 重试）
│       ├── plugins/       # 插件 manifest / 生命周期 / JSON-RPC 桥
│       ├── security/      # 权限策略 + 密钥安全存储
│       ├── project/       # 项目管理 / 文件仓储 / 差异与版本
│       ├── build/         # Docker 与原生编译运行环境
│       ├── headless/      # 无头服务 / Token 鉴权 / 网页 UI
│       ├── terminal/      # 统一终端抽象
│       └── tools/         # 内置工具 + 脱敏日志
├── app/                   # Flutter UI（Windows / Linux 共用一套代码）
│   └── lib/src/
│       ├── state/         # 应用状态
│       └── views/         # 任务区 + 对话区 + 文件区 + 终端
├── headless/              # 无头模式可执行入口（Dart VM）
├── plugins/example-plugin/# 最小 Dart 原生插件示例
├── scripts/               # 一键安装脚本（显示命令与权限）
├── docs/                  # 需求 / 架构 / 安全 / 插件 / 无头说明
└── .github/workflows/     # 打 tag 构建 Windows + Linux 并发布
```

平台差异通过 `platform/` 适配层处理，UI 中不堆叠 Windows/Linux 专属逻辑。

## 核心特性

- **多 Agent 协作**：主控拆解需求 → 任务队列按依赖调度 → 子 Agent 执行 → 结果汇总；支持暂停/继续/取消/重试/重新执行。
- **JSON-RPC 2.0**：request / response / notification，固定 Schema（task_id / parent_task_id / agent_id / type / payload / state / trace）；进程内走内存总线，跨进程/插件走 stdio/WebSocket。
- **OpenAI 兼容模型**：Base URL + API Key + 模型 ID 自定义；流式、连接测试、模型列表、超时、重试；主控与子 Agent 可各用不同模型；密钥加密存储且不写日志。
- **项目与代码**：创建/打开/保存/关闭/切换项目；文件浏览/编辑/搜索/替换；修改前备份、差异展示、撤销/回退/历史版本；路径沙箱。
- **双编译模式**：Docker（隔离 + 资源限制）与原生（复用系统工具 + 一键安装脚本），统一返回 stdout/stderr/exitCode/状态并可随时停止。
- **插件系统**：manifest 声明权限，插件仅通过 JSON-RPC 桥访问宿主能力，未授权不能碰文件/网络/终端；崩溃隔离。
- **Linux 无头模式**：带访问 Token 的网页 UI，默认仅本机监听；支持启动/停止/地址/Token 重生成/监听地址配置。

## 开发

```bash
# 核心库（纯 Dart）
cd core
dart pub get
dart test        # 27 tests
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
