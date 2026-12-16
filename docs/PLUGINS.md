# 插件开发

插件是**独立运行的 Dart 进程**，通过 stdio 上的 JSON-RPC 2.0 与宿主通信。插件不接触宿主内部对象，只能调用宿主按 manifest 与用户授权放行；宿主也能反向调用插件暴露的方法。

## 目录结构

```
plugins/<plugin-id>/
├── manifest.json   # 插件声明与权限
├── main.dart       # 插件入口（dart run）
└── assets/         # 可选资源

plugins/sdk/plugin_sdk.dart   # 插件侧 SDK（无第三方依赖）
```

## manifest 字段

| 字段 | 说明 |
|------|------|
| id | 全局唯一标识（须与 descriptor 的 `plugin` 一致） |
| name | 显示名称 |
| version | 版本号 |
| api_version | 插件 API 版本（须与 descriptor 一致） |
| entry | 入口文件（相对插件根目录） |
| min_host_version | 最低宿主版本 |
| description | 描述 |
| permissions | 权限数组，见下表 |

权限：`filesystem:read` / `filesystem:write` / `network` / `terminal` / `model` / `notification` / `prompt`。未声明的权限调用会返回 `-32003`；危险操作（覆盖 / 删除 / 执行命令）还需宿主二次确认。`prompt` 权限允许插件注册提示词钩子，改写或追加 AI 的系统/用户/规划/总结提示词。

## 宿主暴露的能力

`GET /api/plugins/capabilities` 返回完整目录（当前 21 项）：

| 方法 | 权限 | 说明 |
|------|------|------|
| `host.capabilities` | 无 | 列出全部能力 |
| `host.echo` | 无 | 连通性自检 |
| `fs.list` / `fs.read` / `fs.search` / `fs.history` / `fs.diff` | `filesystem:read` | 列目录 / 读文件 / 搜索 / 版本历史 / 文本差异 |
| `fs.create` / `fs.write` / `fs.delete` / `fs.rename` / `fs.undo` | `filesystem:write` | 新建 / 写入 / 删除 / 重命名 / 撤销 |
| `model.complete` | `model` | 调用已配置的 OpenAI 兼容模型补全 |
| `terminal.run` | `terminal` | 在项目目录执行命令（需确认） |
| `notify.emit` | `notification` | 向宿主推送通知 |
| `tool.register` / `tool.unregister` / `tool.list` | 无 | 向主控 Agent 注册 / 注销 / 列出可被模型调用的工具 |
| `prompt.register` / `prompt.unregister` / `prompt.list` | `prompt`（list 无需权限） | 注册 / 注销 / 列出 AI 提示词钩子（类似 DSH prompt hook） |

文件类能力复用 `Workspace`：路径沙箱、修改前快照、差异与撤销全部生效，插件无法越权访问项目外路径。

## 注册可被模型调用的工具（Agent function calling）

插件不仅能自己调用宿主能力，还能**向主控 Agent 注册工具**，让模型像调用内置工具一样调用插件功能——这是最接近「插件扩展 Agent 能力」的形态。

链路：插件 `tool.register` 登记工具名 / 描述 / JSON Schema → 注册表按权限放行 → SubAgent 调用模型时把这些工具作为 OpenAI `tools` 定义提交 → 模型返回 `tool_calls` → 宿主按工具名路由回注册它的插件进程执行 → 结果作为 `role=tool` 消息回灌模型 → 模型输出最终答复（多轮，默认上限 5 轮）。模型不支持 function calling 时，自动降级为文本协议（`<<<TOOL:{...}>>>`）。

```dart
await plugin.run((p) async {
  await p.registerTool(
    name: 'text.stats',
    description: '统计文本的行数/词数/字符数',
    inputSchema: {
      'type': 'object',
      'properties': {'text': {'type': 'string'}},
      'required': ['text'],
    },
    handler: (args) async {
      final text = (args['text'] as String?) ?? '';
      return {'words': text.split(RegExp(r'\s+')).length};
    },
  );
});
```

工具若需宿主能力（如读写文件），在 `registerTool` 时声明 `permission`，并在 handler 内 `p.call('fs.read', ...)`；权限未声明或未授予时工具无法登记 / 调用（`AgentToolRegistry` 统一校验）。示例插件 `plugins/example-plugin/main.dart` 注册了 `text.stats`（纯本地）与 `fs.peek`（调用宿主文件能力）两个工具。

## 提示词钩子（修改 AI 提示词）

插件可以在 manifest 声明并授权 `prompt` 权限后，用 `prompt.register`（SDK：`registerPromptHook`）注册提示词钩子。宿主在主控规划、子 Agent 组装提示词、生成工作总结时依次调用插件的 `prompt.transform` 方法，插件可以**完整替换**或**前置/追加**提示词。

| stage | 触发时机 |
|-------|----------|
| `system` | 子 Agent 的系统提示词（角色、职责、继承总结、工具规则） |
| `user` | 子 Agent 收到的任务输入（JSON 任务描述） |
| `plan` | 主控 Agent 拆解需求时的规划提示词（system 与 user 各触发一次） |
| `summary` | 子 Agent 生成继承总结时的系统提示词 |
| `*` | 以上全部阶段 |

```dart
await p.registerPromptHook(
  name: 'team-style',
  stage: 'system',      // system / user / plan / summary / *
  priority: 100,        // 数值越小越先执行
  handler: (ctx) async {
    // ctx: { stage, hook, prompt, context: { agent_id, role, ... } }
    return {'append': '回答先给结论；修改代码前先读文件。'};
  },
);
```

钩子返回值：`{'prompt': '完整替换文本'}`、`{'prepend': '前缀'}`、`{'append': '后缀'}`（可同时给出 prepend + append）或纯字符串（完整替换）。返回非法内容 / 抛错 / 超时只跳过该钩子，不影响任务；插件被禁用、卸载或权限被收回后钩子自动失效。`GET /api/prompt-hooks` 可查看当前钩子列表与最近 50 条执行轨迹（阶段、插件/钩子名、优先级、动作、是否改写、前后长度、结果预览、错误或跳过原因）；`POST /api/prompt-hooks/preview`（`{stage, prompt, context?}`）可在不运行任务的情况下预览钩子效果；`POST /api/prompt-hooks/clear` 清空轨迹。网页控制台与桌面端 Agent 面板都提供钩子与最近改写记录的调试展示。

## 用 SDK 写插件

```dart
import '../sdk/plugin_sdk.dart';

Future<void> main() async {
  final plugin = ForgePlugin(pluginId: 'com.example.demo', apiVersion: 1);
  // 暴露给宿主反向调用的方法
  plugin.on('demo.summary', (params) async => {'echo': params});
  await plugin.run((p) async {
    final caps = await p.call('host.capabilities');   // 调用宿主能力
    await p.call('fs.create', {'path': 'a.txt', 'content': 'hi'});
    p.notify('log', 'created a.txt');                  // 主动通知
  });
}
```

SDK 只依赖 `dart:io` / `dart:convert`，插件目录无需 `pubspec.yaml` 即可 `dart run`。首行 stdout 是握手 descriptor，之后每行是一条 JSON-RPC 消息。

## 管理 API

| 端点 | 说明 |
|------|------|
| `GET /api/plugins` | 插件列表与状态、已授权权限 |
| `GET /api/plugins/capabilities` | 宿主能力目录 |
| `POST /api/plugins/install` | 安装（body: `manifest_json`） |
| `POST /api/plugins/load` | 启动常驻进程（body: `id`, `entry`） |
| `POST /api/plugins/call` | 宿主反向调用（body: `id`, `method`, `params?`） |
| `POST /api/plugins/permission` | 用户授权（body: `id`, `grant[]`） |
| `POST /api/plugins/disable` / `unload` | 禁用 / 终止并卸载 |
| `GET /api/plugins/notifications` | 插件通知记录 |
| `GET /api/tools` | 已注册的插件工具列表 |
| `POST /api/tools/call` | 直接调用某工具（body: `name`, `arguments?`），便于调试 |
| `POST /api/tools/unregister` | 注销工具（body: `plugin_id`, `name?`） |

## 生命周期与隔离

安装 → 校验 manifest → 授权 → 初始化 → 运行（常驻 RPC）→ 禁用 / 卸载。

插件启动超时、descriptor 无效、id / api_version 不符、进程异常退出或 handler 抛错，都只把该插件标记为 `crashed` 并记录脱敏错误，宿主任务与其它插件不受影响。`entry` 必须位于 `FORGEAI_PLUGIN_ROOT` 内，防止任意路径执行。

## 端到端验证

- `core/test/plugin_e2e_test.dart`：真实启动插件进程，验证 RPC 创建文件真实落盘、通知推送、宿主反向调用、未声明权限被拒绝。
- `core/test/agent_tool_test.dart`：注册表注册/路由/权限、本地 mock OpenAI 端点解析 `tool_calls`、真实插件进程注册工具后 SubAgent 完整工具回路（工具执行 + 结果回灌，两轮模型调用）；全部 `core test` 全绿。

编译产物实测：编译 headless 可执行文件 → 启动服务 → HTTP 走登录/装插件/load/工具列表/直接调用工具；再配置本地 mock 模型提交需求，消息总线确认模型发起 `tool_calls`、插件工具真实执行（`text.stats` 返回行数/词数/字符数）并回灌模型得到最终答复。

## 首版范围

首版支持 Dart 原生插件；`network` 权限已定义但宿主尚未注册对应能力方法。脚本插件与在线插件市场列入后续版本。
