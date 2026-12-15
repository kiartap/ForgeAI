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

权限：`filesystem:read` / `filesystem:write` / `network` / `terminal` / `model` / `notification`。未声明的权限调用会返回 `-32003`；危险操作（覆盖 / 删除 / 执行命令）还需宿主二次确认。

## 宿主暴露的能力

`GET /api/plugins/capabilities` 返回完整目录（当前 15 项）：

| 方法 | 权限 | 说明 |
|------|------|------|
| `host.capabilities` | 无 | 列出全部能力 |
| `host.echo` | 无 | 连通性自检 |
| `fs.list` / `fs.read` / `fs.search` / `fs.history` / `fs.diff` | `filesystem:read` | 列目录 / 读文件 / 搜索 / 版本历史 / 文本差异 |
| `fs.create` / `fs.write` / `fs.delete` / `fs.rename` / `fs.undo` | `filesystem:write` | 新建 / 写入 / 删除 / 重命名 / 撤销 |
| `model.complete` | `model` | 调用已配置的 OpenAI 兼容模型补全 |
| `terminal.run` | `terminal` | 在项目目录执行命令（需确认） |
| `notify.emit` | `notification` | 向宿主推送通知 |

文件类能力复用 `Workspace`：路径沙箱、修改前快照、差异与撤销全部生效，插件无法越权访问项目外路径。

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

## 生命周期与隔离

安装 → 校验 manifest → 授权 → 初始化 → 运行（常驻 RPC）→ 禁用 / 卸载。

插件启动超时、descriptor 无效、id / api_version 不符、进程异常退出或 handler 抛错，都只把该插件标记为 `crashed` 并记录脱敏错误，宿主任务与其它插件不受影响。`entry` 必须位于 `FORGEAI_PLUGIN_ROOT` 内，防止任意路径执行。

## 端到端验证

`core/test/plugin_e2e_test.dart` 会真实启动示例插件进程，验证：RPC 创建文件真实落盘、通知推送、宿主反向调用、未声明权限被拒绝（`core test` 全绿）。

## 首版范围

首版支持 Dart 原生插件；`network` 权限已定义但宿主尚未注册对应能力方法。脚本插件与在线插件市场列入后续版本。
