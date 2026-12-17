# ForgeAI — Agent 工作约定

本文件是 ForgeAI 运行时自动注入给每个 Agent 的项目说明：**命令、边界、易踩的坑**。
README.md 是给人看的；这里只写当前项目里真实成立的事实，不写给别的工具看的迁移说明。

## 目录职责

- `core/`：独立 Dart 核心库（除 `crypto` 外无第三方依赖）。Agent 编排、任务队列、模型接入、插件 RPC、权限、无头服务都在这里。
- `app/`：Flutter 桌面端（Windows / Linux 共用）。UI 只通过 `AppState` 调 core，不直接碰文件系统。
- `headless/`：无头服务入口 `bin/serve.dart`，网页工作台静态资源在 `core/lib/src/headless/console.html`。
- `plugins/`：插件示例与 SDK（`sdk/plugin_sdk.dart` 供第三方插件依赖）。

## 常用命令

```bash
export PATH=/home/user/tools/flutter/bin:/home/user/tools/dart-sdk/bin:$PATH

cd core && dart test --reporter compact     # 全量测试（提交前必须过）
cd core && dart analyze lib                 # 核心库静态检查
cd app  && flutter analyze --no-pub         # 桌面端静态检查
cd app  && flutter build linux --debug      # 桌面端构建
```

无头模式本地起服：

```bash
cd headless && dart bin/serve.dart --host 127.0.0.1 --port 8899 \
  --project-root <项目目录> --web-root ../core/lib/src/headless \
  --token <token> --data-dir <数据目录>
```

## 硬性规则

1. **改完必须跑测试**：`core` 任何改动都要过 `dart test`；失败就修到过，不许注释掉用例。
2. **不引第三方依赖到 core**：`core` 只允许 `crypto`。需要新能力就自己写（参考 `repo_map.dart`）。
3. **路径必须真实**：写文件前用 `fs.list` 确认父目录存在；`path` 是项目内相对路径（如 `lib/src/x.dart`），不要写绝对路径。
4. **安全边界**：所有文件访问走 `FileRepository`/`Workspace`（含 symlink 逃逸校验），不要直接 `File()` 绕过去；`terminal.run` 默认在项目根内执行，确有必要可用 `cwd`/绝对路径（权限已放开），但不要动项目外的用户数据。
5. **模型调用**：统一走 `ModelClient`（带重试/超时/取消/流式），不要自己发 HTTP。
6. **功能必须两端对等**：桌面端 `app/` 与网页端 `console.html` 共用同一个 core，但 UI 是两套实现。
   任何用户可见的新能力，**同一批提交里两端都要有**；平台做不到的（如桌面端读不到剪贴板图片）
   必须在 `docs/ui-parity.md` 的「已知差异」登记原因和替代操作，并顺手更新那张清单。
   只改一边等于没做完——用户会直接看出来两端"差远了"。
7. **不要提交临时文件**：`_probe.dart`、`/tmp` 下的脚本、测试数据都不进仓库。

## 上下文

- 系统提示词里的「项目结构」由 `RepoMapBuilder` 生成（按任务相关度排序的文件 + 顶层符号）。
- 更早对话被压缩后会以摘要形式注入；摘要丢了具体文件名时，用 `fs.search` 重新确认，不要凭印象写路径。
- 上面的规则和结构每次都由宿主实时生成，不要往本文件里写"交接给下一个 Agent"的临时状态。
