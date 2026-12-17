# ForgeAI vs deepseek-harness(dsh)：同一问题下"模型到底看到了什么"

## 方法

两边都指向同一个本地端点，端点只做一件事：把收到的请求原样落盘，再回一条固定回复。
同一个 workspace、同一个问题（"列出这个目录里有什么文件"），只比**模型实际收到的输入**，
这样能排除模型采样差异，直接看 harness 喂了什么。

- dsh：`@deepseek-ai/dsh` 0.3.0-rc.3，`dsh --profile headless`，走 Anthropic Messages 协议（`/v1/messages`）。
- ForgeAI：`dart bin/serve.dart` 起网页服务，`POST /api/requirement` 带 `tool_mode`，走 OpenAI chat/completions。

## 数据（同一问题，单位：字符）

| 观测量 | dsh headless | ForgeAI 精简 | ForgeAI 标准 | ForgeAI 全部 |
|---|---|---|---|---|
| 工具数 | 24 | 5 | 8 | 17 |
| system 提示词 | 3475 | 467 | 966 | 840 |
| 工具 schema 合计 | 21238 | 1933 | 3432 | 5597 |
| 单工具描述均值 | 885 | 387 | 429 | 329 |
| 单轮总输入 | 31528 | 2585 | 4502 | 6387 |

## 结论

1. **不是"提示词越短越聪明"。** dsh 的输入是 ForgeAI 的五倍，却常被评价更"稳"。
   差别不在长度，在**信息放在哪**：dsh 的 system 只有跨工具的纪律（先读后写、
   看 exit code、别拿 shell 顶替 read/grep、后台任务怎么收），每个工具"什么时候用、
   必填什么、常见错法"全写在工具自己的 description 里（平均 885 字符）。
2. **ForgeAI 旧版把规则挤成一段长句**（一口气十几条），模型读后半截容易掉线；
   工具描述平均只有 300 字符，"fs.read / 读取项目内文本文件的内容"这种等于没写用法，
   于是模型只能靠 system 里那句话猜，猜错就是漏 `path`、拿 `cat` 顶 `fs.read`。
3. **技能不该整篇塞进 prompt。** 旧版把每个技能的步骤全文写进 system，
   与当次任务无关的手册也在占注意力；dsh 把 skill 做成一个工具，用到才读。

## 已按此改造（commit d1ec436）

- 角色提示词改成一条一行、可当场核对的交付规则。
- `fs.read` / `fs.search` / `fs.delete` / `terminal.run` 补足"何时用哪个、别拿 shell 拼"。
- 技能默认只注入索引（名字 + id + 一句描述 + `skill.read` 取全文）。
- 实测 standard 档 system 1404 → 966 字符，full 档 1278 → 840 字符。

## 还没做的真实对比

上面只比了"输入"。要跑"同模型同问题的输出对比"，需要一个真实 OpenAI 兼容端点：
`base_url` + `model_id` + `api_key`（可用 `POST /api/models` 配进 ForgeAI，
dsh 侧用 `DEEPSEEK_BASE_URL` + `DEEPSEEK_API_KEY` 指到同一端点）。
两边跑同一批问题，记录：首轮耗时、模型调用次数、token、改对/改错的文件数。

## 真实模型对比（用同一个端点、同一个模型）

模型 `deepseek-v4-pro`，同一个 key，同一个最小 Node 项目（`cmp-demo`：`src/calc.js` 故意把
`add` 写成 `Math.abs(a)+Math.abs(b)`），两边各跑三个任务，跑完都 `node test.js` 复核。

| 任务 | ForgeAI | dsh | 结果 |
|---|---|---|---|
| Q1 读项目并说明每个文件 | 43s / 7 次工具 / 9.3k+1.4k tok | 131s / 6 次 / 0.9k+13.3k cache+0.6k | 都对 |
| Q2 修 bug 并跑测试 | 28s / 4 次 / 10.4k+0.4k | 327s / 7 次 / 0.7k+6.7k cache+0.1k | 都对 |
| Q3 加 CLI + 改 README + 验证三条命令 | 94s / 11 次 / 25.4k+2.2k | 314s / 11 次 / 1.7k+26.4k cache+0.7k | 都对 |

（dsh 的 input 不含 cacheRead；它的提示词前缀稳定，服务端缓存命中很高，所以计费 token 少，
但每一步都要重发大上下文再思考一遍，墙钟时间是 ForgeAI 的三到四倍。）

### 结论

1. **"同一个模型到我这儿就变笨"在当前版本上没复现。** 三个任务两边都对，ForgeAI 更快。
   之前"笨"的主因是提示词把规则挤成一段长句、工具描述只有一句话、技能全文塞提示词，
   这些已经修掉（见上一节）。
2. **dsh 强在 token 效率，不强在速度。** 它把 system 与工具前缀固定住，吃满 prompt cache；
   代价是回合之间没有"跳步"，每一步都重新读一遍完整上下文，越到后面越慢。
3. **ForgeAI 还能再偷一手：让前缀稳定。** 现在 standard 档按任务挑选工具，同一 job 里
   规划调用与执行调用的工具集不同，前缀变了缓存就用不上。同一 job 内固定工具集，
   能直接拿到 dsh 那个 cacheRead 效果。
4. **dsh 的上手成本是真成本。** 想用自己的 OpenAI/Anthropic 兼容端点，得改 profile 的
   `cordis.patch.yml` 指定 provider 与模型，默认模型名（deepseek-flash）在你的端点上直接 404。
