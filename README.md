# ForgeAI

跨平台 AI Agent 代码编写工具：本地或移动端提出开发需求，主控 AI 拆解任务、制定计划，分发给多个子 AI 并行/串行执行，完成代码生成、项目分析、文件读写、命令执行、调试、测试及工程管理。

## 架构

```
ForgeAI/
├── core/                  # 独立可复用 Dart 库：核心引擎
│   ├── lib/src/rpc/       # JSON-RPC 2.0 + 固定消息 Schema
│   ├── lib/src/bus/       # 进程内消息总线
│   ├── lib/src/agents/    # 主控 Agent / 子 Agent / 工具接口
│   ├── lib/src/tasks/     # 任务模型 + 依赖调度队列
│   ├── lib/src/models/    # OpenAI 兼容模型接入（流式 + 重试）
│   ├── lib/src/plugins/   # 插件 manifest / 生命周期 / JSON-RPC 桥
│   ├── lib/src/security/  # 权限策略 + 密钥安全存储
│   └── lib/src/terminal/  # TerminalShell 终端抽象
├── app/                   # Flutter UI（Android / Windows / Linux 三端）
│   └── lib/src/
│       ├── state/         # AppState 状态管理
│       └── views/         # 任务区 + 对话区 + 文件区 + 终端
├── plugins/
│   └── example-plugin/    # 最小 Dart 原生插件示例
└── .github/workflows/     # 打 tag 自动构建三端并发布 releases
```

## 核心特性

- **多 Agent 协作**：主控拆解需求 → 任务队列按依赖调度 → 子 Agent 执行 → 结果汇总；支持取消/重试/回退
- **JSON-RPC 2.0 通信**：request / response / notification，固定 Schema（task_id / parent_task_id / agent_id / type / payload / state / trace）；进程内走内存总线，跨进程走 stdio/WebSocket
- **OpenAI 兼容模型**：Base URL + API Key + 模型 ID 自定义；流式输出、连接测试、重试、错误提示；主控与子 Agent 可各用不同模型；密钥加密存储，不写日志
- **插件系统**：manifest 声明权限，插件仅通过 JSON-RPC 桥访问宿主能力，未授权不能碰文件/网络/终端
- **安全**：权限区分只读/写入/网络/终端；危险操作二次确认；项目路径沙箱（不可逃逸）；操作日志

## 开发

```bash
# 核心库（纯 Dart，任何有 Dart 3.5+ 的环境）
cd core
dart pub get
dart test        # 17 tests
dart analyze     # 0 errors

# Flutter 应用（三端共用一套代码）
cd app
flutter pub get
flutter run -d linux      # 或 windows / android
```

## 构建发布

推送 `v*` tag（如 `git tag v0.1.0 && git push origin v0.1.0`），GitHub Actions 自动：

- Linux x64 release 包
- Windows x64 release 包
- Android APK
- 创建 GitHub Release 并上传三端产物

## 许可证

[GPL-3.0](LICENSE) · Copyright (C) 2025 kiartap