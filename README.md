# Checkalive

本项目通过 GitHub Actions 用一个 AnyRouter Key 测试指定的 Claude、GPT 和 Gemini 模型. 每个模型单独计时、重试、通知和保存接力状态.

## 它会做什么

1. 每天 UTC 18:00（北京时间/新加坡时间次日 02:00）启动；也可以在 Actions 手动启动或用 Once 单次测试。
2. 清单中每个模型独立测试，请求完成后等待 2 秒再探测. `ANYROUTER_PROBE_MIN_SEC` 和 `ANYROUTER_PROBE_MAX_SEC` 可设置等待范围.
3. 某个模型成功后发 Telegram 或 QQ 邮件提醒"可以使用"，然后按 `ANYROUTER_KEEPALIVE_SEC` 决定：
   - 留空时工作流默认每次等待 2 秒保活.
   - `0`：不保活，该模型发完通知就结束；全部所选模型结束后停止 relay；
   - `N` 或 `A-B`：固定 N 秒，或 A 到 B 秒随机。
4. 保活持续到你手动停止；约 4 小时 50 分钟时自动 relay 下一棒，避免 GitHub Actions 的单次时长上限。
5. relay 只传阶段、模型名、通知标记和链路时间，不传 key、邮箱或 SMTP 授权码。

## 配置

进入 `Settings -> Secrets and variables -> Actions`：

| 名称 | 类型 | 用途 |
| --- | --- | --- |
| `ANYROUTER_TOKENS` | Secret | 一个 key；兼容多行格式，只使用第一条非空行 |
| `TG_BOT_TOKEN` | Secret | 可选，Telegram Bot Token，接收成功和配置错误提醒 |
| `TG_CHAT_ID` | Secret | Telegram 通知接收会话的 chat id |
| `QQ_EMAIL` | Secret | 可选，接收成功和配置错误提醒 |
| `QQ_SMTP_AUTH_CODE` | Secret | 可选，QQ 邮箱 SMTP 授权码，不是登录密码 |
| `ANYROUTER_MODELS` | Variable | 可选 JSON 清单，可分别列出要探测的模型；未设置时读取仓库里的 `models.json` |
| `ANYROUTER_KEEPALIVE_SEC` | Variable | 可选；保活间隔，见上 |

默认清单只选择图片标亮的三个模型：Claude Fable 5.2、Gemini 4 Neon 和 Gemini 4 Carbon. GPT 清单为空, 因此不安装或运行 Codex CLI.

`ANYROUTER_MODELS` 使用完整模型 ID, 每种协议后跟模型数组. 要更改默认选择, 编辑仓库根目录的 `models.json`, 或在仓库 Variables 中新增 `ANYROUTER_MODELS`, 值如：

```json
{"claude":["claude-fable-5-2"],"gpt":[],"gemini":["gemini-4-neon","gemini-4-carbon"]}
```

在 `Anyrouter Keepalive` 或 `Anyrouter Keepalive (Once)` 的 Run workflow 页面也可填写 `models` JSON, 只覆盖这一次运行. 手动选中新清单时对应模型都会重新探测. 自动 relay 会沿用开始时的清单, 分别继承每个模型的阶段; 加入、移除或重命名模型后应从 start 重新开始.

### Claude 的 1M 上下文

Claude 模型使用所填 ID 原样发起测试, Gemini 每个 ID 通过 Gemini v1beta `generateContent` 接口单独探测.

默认地址是 `https://anyrouter.top/v1`，手动输入 `base_url` 时会去掉多余末尾斜杠。

## 请求是怎样发出的

- Claude 池通过 Claude Code CLI 请求 Anyrouter，使用临时隔离的 HOME 和配置目录。
- GPT 池通过 Codex CLI 请求 Anyrouter 的 Responses 接口。脚本临时生成只含地址、模型名和 `wire_api = "responses"` 的 Codex 配置；key 只放进子进程的 `OPENAI_API_KEY` 环境变量，不写进配置、不放进命令参数。
- Gemini 池用 curl 请求 `/v1beta/models/{model}:generateContent`, 通过 `x-goog-api-key` 传入 Key. 请求包含 `contents[].parts[].text` 和 `generationConfig.maxOutputTokens`, 响应以 `candidates[].content.parts[].text` 中有实际文本为成功. 地址从 Anyrouter 根地址或 `/v1` 自动转换为 `/v1beta`, Key 保存在私有 curl 配置中.

临时目录在每次请求结束或被停止时清理，不会读取或覆盖运行环境原有的 Claude Code / Codex 用户配置。

## 正式停止方式

在 `Actions -> Anyrouter Keepalive -> Run workflow` 中选择 `mode=stop`。stop job 会写一个保存一天的 stop marker，并两次扫描、取消同一工作流里排队或运行中的旧链。

直接点某个 run 的 **Cancel** 只能兜底：它不会写 marker，已经 dispatch 但尚未启动的下一棒可能重新运行。第二天的 cron 会生成新的链路时间，不会被前一天的 stop marker 永久挡住；永久停用请在 Actions 页面禁用 workflow。

GitHub Actions 无法自动感知你是否已经在本地开始使用 Anyrouter；用完后仍要手动运行 mode=stop。或者把 `ANYROUTER_KEEPALIVE_SEC` 设成 `0`，可用即通知、通知完即停。

## 工作流

| 工作流 | 用途 |
| --- | --- |
| `Anyrouter Keepalive` | 定时探测所选模型、保活、relay、`mode=stop` |
| `Anyrouter Keepalive (Once)` | 对所选模型各请求一次, 不 relay, 适合短测 |

旧的 legacy 入口（`keepalive.sh`、`run-all.sh`、`monitor-recovery`）已删除。

## 怎么看 Actions 日志

日志是中文的，每次请求一行，不输出 prompt、key、模型回答或 CLI 原始报错：

```
[Claude池] 阶段=探测中 模型=claude-opus-5-5 状态=限流 HTTP=429 耗时=3秒 CLI退出码=1 原因=容量受限
[Claude池] 阶段=探测中 下次等待=7秒
[GPT池] 阶段=保活中 模型=gpt-5.5 状态=成功 HTTP=000 耗时=12秒 CLI退出码=0 原因=收到回复
[Gemini池] 阶段=探测中 模型=gemini-2.5-pro 状态=成功 HTTP=200 耗时=4秒 CLI退出码=0 原因=收到回复
```

| 字段 | 含义 |
| --- | --- |
| 阶段 | 探测中 / 保活中 / 配置错误 / 已完成 / 已停止 |
| 状态 | 成功 / 限流 / 可重试 / 无效 |
| HTTP | CLI 能安全提供的状态码；`000` 表示 CLI 没给，不是真的 HTTP 000 |
| CLI退出码 | 始终是非负整数；超时为 `124` |
| 原因 | 见下表 |

| 原因 | 内部代码 | 说明 |
| --- | --- | --- |
| 容量受限 | `capacity_limited` | 429/503/529，继续探测 |
| 鉴权失败 | `authentication_error` | key 无效，池进入配置错误 |
| 模型不存在或协议不兼容 | `model_or_protocol_error` | 自动换下一个候选模型，没有候选则配置错误 |
| 请求超时 | `request_timeout` | 继续重试 |
| 网络错误 | `transport_error` | TLS/DNS/连接问题，继续重试 |
| 响应流中断 | `response_stream_error` | Codex Responses 流提前断开 |
| 上游错误 | `upstream_error` | 5xx；Codex 显示的 "We’re currently experiencing high demand" 就是上游 500，继续探测 |
| CLI命令不可用 / CLI参数错误 / CLI配置错误 | `cli_*` | 本地安装或参数问题 |

内部代码（右列）是 state 文件和 relay 用的英文值, 日志显示中文. Claude 子进程关闭 CLI 自带重试（`CLAUDE_CODE_MAX_RETRIES=0`）, 由池 worker 按工作流配置的 2 秒等待时间重试.

三个池的状态、通知标记和通知渠道彼此独立；Telegram 或邮件发送失败只记一条错误，不会回退池状态。

## 安全与本地测试

真实 key 只在 GitHub Secret 中使用，只通过环境变量传给子进程，不出现在命令参数、workflow input、relay body、artifact、邮件或日志里。

本地测试：

```
bash tests/run-tests.sh
```

测试使用假 `claude`、假 codex、假 `curl`、假 key 和临时 HOME，不会访问真实 Anyrouter。需要 bash、python3、GNU `timeout`。

项目不承诺请求一定能提高优先级，只报告实际观察到的成功、429、网络故障或配置错误。请遵守上游的服务条款和 GitHub Actions 使用限制。
