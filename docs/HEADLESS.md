# Linux 无头模式

无头模式不依赖桌面环境，启动后运行核心服务、任务系统与网页服务，通过浏览器访问，页面结构与本地 UI 保持一致（对话/任务/文件/终端四大区域）。

## 启动

```bash
cd headless
dart pub get
dart bin/serve.dart --project-root /path/to/project
```

首次启动若未配置 Token，程序会随机生成并加密保存。查看访问地址与 Token 提示：

```bash
dart bin/serve.dart --status
```

## 访问

1. 浏览器打开程序输出的访问地址（默认 `http://127.0.0.1:8787`）。
2. 输入访问 Token 完成登录。
3. 登录后可使用：创建项目、提交需求、查看计划/任务/差异/终端/日志、取消任务、切换 Agent。

无 Token、Token 错误、会话过期或权限不足时无法进入。

## 服务管理

- 启动：`dart bin/serve.dart start`（或默认直接启动）
- 停止：`dart bin/serve.dart stop`
- 查看访问地址：`dart bin/serve.dart --status`
- 重新生成 Token：`dart bin/serve.dart --regen-token`
- 配置监听地址：`--host <addr> --port <port>`（绑定 `0.0.0.0` 需 `--confirm-lan` 显式确认）

## 安全默认

- 默认只监听 `127.0.0.1`，不暴露到公网。
- 支持 HTTPS（配置证书/密钥路径）与反向代理（配置真实 IP 头）。
- Token 不进命令行参数、URL 或普通日志；明文仅在生成时展示一次。
- 防暴力：失败锁定、会话过期、频率限制。

网页 UI 资源位于 `core/lib/src/headless/console.html`，由 `WebServer` 读取；从其他工作目录运行时，可用 `--web-root` 指定资源目录。
