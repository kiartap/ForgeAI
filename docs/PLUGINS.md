# 插件开发

## 目录结构

```
plugins/<plugin-id>/
├── manifest.json   # 插件声明与权限
├── main.dart       # 首版 Dart 原生入口
└── assets/         # 可选资源
```

## manifest 必含字段

| 字段 | 说明 |
|------|------|
| id | 全局唯一标识 |
| name | 显示名称 |
| version | 版本号 |
| api_version | 插件 API 版本 |
| entry | 入口模块 |
| min_host_version | 最低宿主版本 |
| description | 描述 |
| permissions | 权限数组：`network` / `filesystem:read` / `filesystem:write` / `terminal` / `model` / `notification` |

示例见 `plugins/example-plugin/manifest.json`。

## 权限与通信

- 插件不能直接访问宿主内部对象，只能通过宿主提供的 JSON-RPC API 调用能力。
- 宿主根据 manifest 与用户授权控制权限；未声明或未授权的权限调用返回 `-32003`。
- 未知方法返回 `-32601`；插件内部异常被隔离，返回 `-32000`，不影响宿主。

## 生命周期

安装 → 校验 manifest → 授权 → 初始化 → 运行 → 禁用 / 卸载。

崩溃时宿主仅将该插件标记为 `crashed` 并记录脱敏错误，项目与任务状态保持不变。

## 首版范围

首版仅支持 Dart 原生插件。脚本插件与在线插件市场列入后续版本。
