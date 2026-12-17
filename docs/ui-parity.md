# 网页端 / 桌面端 功能对等清单

两端（`core/lib/src/headless/console.html` 与 `app/lib/...`）共用同一个 `forgeai_core`，
**用户能看到、能操作的每一个能力，两端必须同时具备**。这条是硬规则，不是建议：

- 新功能在一端做完，另一端同一批改完再提交；提交信息里写清两端各改了哪个文件。
- 做不到对等时（平台限制），必须在下面的「已知差异」里登记：原因 + 用户侧的替代操作，
  并且不允许悄悄只在网页端加东西。
- 改完这份清单要跟着改（勾选状态 + 文件位置）。

## 对等项（两端都应具备）

| 能力 | 网页端 | 桌面端 | 状态 |
|---|---|---|---|
| 发文本需求 / 排队 / 停止 | `console.html` composer + `POST /api/requirement` | `views/widgets/composer.dart` + `AppState.submitRequirement` | 一致 |
| 计划模式三档（直接执行 / 计划后确认 / 计划后自动应用） | `planChip` 弹层 | `_PlanModeChip` | 一致 |
| 工具档位三档（精简 / 标准 / 全部） | `toolChip`，localStorage 记忆 | `_ToolModeChip`，`ui_state.json` 记忆 | 一致 |
| 模型与思考强度选择 | composer 模型弹层（`renderModelPopover`） | `_ModelEffortButton` + `_PillSlider` | 一致 |
| 思考档位自动探测（上游 `/models` 不声明时实测） | `/api/models` 保存与 `/api/models/discover` 都调 `probeReasoningEfforts` | `AppState.discoverModels` 同样调用 | 一致 |
| 滑块松手不回弹（先落位再保存，乐观更新） | `paintMpTrack` + `end()` 目标索引直落 | `_PillSliderState._settle` + `didUpdateWidget` 认可后再放开 | 一致 |
| 最高档流星效果（12 条长拖尾 + 轨道内发光） | `.mp-meteor`（`nth-of-type` 错峰） | `_MeteorPainter`（12 条） | 一致 |
| 图片附件（选了图再发，模型自己决定看不看） | 粘贴 / 拖拽 / 图片按钮 → `POST /api/attachments` | 图片按钮 → 项目内选图面板，`draftAttachments` | 一致（入口不同，语义同） |
| 自己发的图片在气泡里显示 | `msg-user-imgs` 缩略图 | `_UserImageStrip` 缩略图 | 一致 |
| 点开看大图 | 灯箱 `openLightbox` | `_openImage` 弹层（可缩放） | 一致 |
| 回复里 `![x](相对路径)` 内嵌图 | `renderMarkdown` 里的 img | `MarkdownView._buildImage` | 一致 |
| `shot.page` 截图 + 回贴 | 同 core 工具 | 同 core 工具 | 一致 |
| 多 Agent 并行（同层任务同时开跑） | 派发器 `readyBatch` + 并发空位 | 同 core | 一致 |
| 主控值守（失败必巡检 / 收工前验收 / 经理自己加活） | 值守循环 + 活动流 `supervisor` 卡片 | 同 core | 一致 |
| 多 Agent 参数（并发 5 / 各项上限 3 / 巡检间隔） | 设置 → 多 Agent | 设置 → 多 Agent | 一致 |
| 值守模式三选（自动 / 总是值守 / 不值守） | 设置 → 多 Agent 下拉 | 设置 → 多 Agent 分段按钮 | 一致（控件形态不同） |
| 子 AI 开孙 AI（层级派活 + 深度限制） | 同 core 工具 `agent.delegate` | 同 core 工具 | 一致 |
| 子 Agent 思考 / 指令 / 结果实时流 | 活动流卡片 | `_TaskActivitiesPanel` | 一致 |
| 文件改动 chip（+行数） | `file-chips` | `turn.files` + `_FileChip` | 一致 |
| 技能（Skill）管理 | 设置 → 技能 | 设置 → 技能 | 一致 |
| MCP 服务器管理 | 设置 → MCP | 设置 → MCP | 一致 |
| 插件 | 设置 → 插件 | `plugins_panel.dart` | 一致 |
| 环境自检 / 自装工具（`env.list` / `env.install`） | 同 core 工具 | 同 core 工具 | 一致 |
| 环境记录（Agent 补过什么、是否还在 bin、可移除） | 设置 → 环境（`env.json`，`/api/toolchain`） | 设置 → 环境（读同一份 `env.json`） | 一致 |
| 装不上时给原因 + 静态二进制方案 | 失败弹窗：原因/下一步/命令 + 「让 Agent 执行这条」 | 缺命令行「不用 root：复制静态安装命令」 | 一致（网页可直接派活，桌面复制到对话） |
| 自我扩展（`skill.save` / `mcp.add` / `self.status`） | 同 core 工具 | 同 core 工具 | 一致 |
| 会话记录（换设备/刷新后还在） | `sessions.json` + 侧栏会话列表 | `turns.json` | 一致 |
| 本次用量 token 显示 | `usage-line` | 状态栏 / 消息下方 | 一致 |
| HTML 产物打开 | 内嵌预览面板（桌/平板/手机三档宽度） | 系统默认浏览器打开 | **已知差异**，见下 |

## 已知差异（登记在案）

1. **桌面端不能直接粘贴图片。** Flutter 读剪贴板只能拿到文本，图片要原生插件
   （`super_clipboard` 之类）。桌面端的替代路径：把图放进项目目录 → 点输入框
   左侧「图片」按钮选图；或者在对话里让 Agent 用 `shot.page` 自己截。
   网页端不受影响（浏览器原生支持粘贴）。
2. **桌面端没有内嵌浏览器。** HTML 产物用系统默认浏览器打开，不做内嵌 iframe 预览。
   要内嵌需要 `webview` 原生依赖，体积与稳定性代价大，暂不做。
3. **桌面端窗口无法在 CI/沙箱里构建。** 沙箱缺 GTK/clang++，桌面端只跑
   `flutter analyze`；真机验证由发布的桌面安装包完成。

## 提交前自检

- [ ] 这次改的东西，两端都改了吗？没改的那端，在「已知差异」写清原因了吗？
- [ ] `cd core && dart analyze lib`、`cd app && flutter analyze --no-pub` 都干净？
- [ ] `cd core && dart test --reporter compact` 全过？
- [ ] 这份清单更新了吗？

## 思考档位为什么常常「探测不出来」

多数中转/代理的 `GET /v1/models` 只回 `{id, type, display_name}`，不带任何能力字段，
所以「读声明」永远读不到档位——这不是客户端 bug。

ForgeAI 的做法是**主动探测**（`ModelClient.probeReasoningEfforts`）：

1. 先发一个非法档位 `__forgeai_invalid_effort__` 做对照。
   - 返回 200 → 上游忽略 `reasoning_effort`，探出来也没用，直接说明「不支持」；
   - 返回 400/422 → 上游校验枚举，继续。
2. 并发发 `minimal / low / medium / high / xhigh`，200 收下、400/422 剔除。
3. 结论写进 `reasoning_efforts` 并在设置页/模型弹层显示原因，用户不用再手工填。

实测（`api.xn--kivr2n.fun`，2026-12-17）：`/models` 无任何能力字段，但对非法档位返回
`400 code=11133`，对 `minimal/low/medium/high/xhigh` 均 200 —— 探测可用，约 4–5 秒。
