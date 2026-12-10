<p align="center">
  <img src="https://raw.githubusercontent.com/zjlgdx/parlance/main/Mascot.png" alt="Parlance 鹦鹉" width="120" height="120">
</p>

<h1 align="center">Parlance</h1>

<p align="center">读懂 coding agent 的话，说得地道。</p>

<p align="center"><a href="README.md">English</a> · 简体中文</p>

<p align="center">
  <a href="#安装">安装</a> ·
  <a href="#设置">设置</a> ·
  <a href="#使用">使用</a> ·
  <a href="#claude-code">Claude Code</a> ·
  <a href="#隐私">隐私</a> ·
  <a href="https://parlance.work/">Parlance for Mac</a>
</p>

> [!NOTE]
> 本文是英文 [README](README.md) 的译文。两者不一致时以英文版为准。

`pl` 是一个免费、开源的 macOS 与 Linux 命令行工具，帮你和 coding agent 打交道：

- **`pl fix`** 用你写给 agent 的语言，把你的提示词改写成地道的表达。
- **`pl explain`** 把 agent 的输出翻译成你的母语并加以解释，可以附带上下文和更深入的讲解。输入可以是一句话、一条 shell 命令、一段代码、一整篇文档，或者 Claude Code、Codex、pi 会话的最新一条回复。

它用到两种语言：写给 agent 的**目标语言**（默认英语）和你的**母语**（默认中文）。把 `target_language` 和 `native_language` 设成任意 BCP 47 标签（如 `de`、`ja`）即可。模型提供商和 API Key 由你自己提供。

Parlance for Mac 是另一款付费、闭源的 App，与 `pl` 共用同一个核心：在任何 App 里用全局快捷键唤出浮窗，把结果贴回你正在打字的输入框，还能解释屏幕上无法选中的文字。详见 [parlance.work](https://parlance.work/)。

## 安装

```bash
brew install zjlgdx/tap/parlance
pl --version
```

Homebrew 安装的是预编译的通用二进制（Apple 芯片与 Intel 都能用）。需要：

- **macOS 14 或更高版本**
- **Command Line Tools**：Homebrew 的安装脚本会顺带装好，不需要 Xcode。

不用 Homebrew 时，用 `curl` 从 [Release 页面](https://github.com/zjlgdx/parlance/releases/latest) 下载二进制，核对后放进 `PATH`（把 `VERSION` 换成版本号，例如 `0.7.0`）：

```bash
curl -fLO https://github.com/zjlgdx/parlance/releases/download/vVERSION/pl-VERSION-macos-universal.tar.gz &&
curl -fLO https://github.com/zjlgdx/parlance/releases/download/vVERSION/pl-VERSION-macos-universal.tar.gz.sha256 &&
shasum -a 256 -c pl-VERSION-macos-universal.tar.gz.sha256 &&
mkdir -p ~/.local/bin && tar -xzf pl-VERSION-macos-universal.tar.gz -C ~/.local/bin pl
```

请用 `curl` 下载，不要用浏览器：浏览器会把文件标记为从网上下载的，macOS 随后会拒绝运行它。

> [!NOTE]
> 如果运行 `pl` 时启动的是 Apple 自带的 plist 工具，可能是安装前就打开的终端还记着旧位置：运行 `rehash`（zsh）或 `hash -r`（bash），或者新开一个终端。仍然如此的话，检查 `which pl`：`PATH` 里 Homebrew 的 `bin` 目录必须排在 `/usr/bin` 前面。按 Homebrew 的 `brew shellenv` 说明配置你的 shell。

在 Linux 上，用 [swift.org](https://www.swift.org/install/linux/) 提供的 Swift 6.2 或更高版本从源码构建；没有 Linux 的二进制文件或软件包。

```bash
git clone https://github.com/zjlgdx/parlance.git
cd parlance
swift build -c release
install -D -m 0755 .build/release/pl ~/.local/bin/pl
```

Linux 上没有钥匙串，所以 `pl auth set` 在那里不可用：请通过提供商的环境变量或 `api_key_cmd` 把 Key 交给 `pl`。

## 设置

1. **把 API Key 存进钥匙串**，要在交互式终端里操作。`auth set` 读取 Key 时不回显，也不会发验证请求。在 Linux 上，改为设置提供商的环境变量（如 `DEEPSEEK_API_KEY`）或配置 `api_key_cmd`。

   ```bash
   pl auth set --provider deepseek
   pl auth status --provider deepseek
   ```

2. **创建配置文件**，路径是 `pl config path` 打印的那个，在里面选择提供商和语言。`pl` 不会替你写这个文件。

   ```bash
   pl config path
   ```

   ```toml
   provider = "deepseek"
   target_language = "en"
   native_language = "zh-Hans"
   tone = "agent"
   ```

   提供商 ID 有 `deepseek`、`gemini`、`openai`、`claude` 和 `compatible`。用 `compatible` 时，在 `[providers.compatible]` 下配置 `base_url` 和 `model`。

3. **检查** `pl` 实际会用的设置：

   ```bash
   pl config show
   ```

命令行选项优先于配置文件。`auth status` 和 `config show` 会报告 Key 的来源，但不显示 Key，也不执行 Key 助手。

## 使用

### 用 `pl fix` 改写

```bash
pl fix "帮我把这个函数拆开，太长了"                           # 改写成目标语言
pl fix "make this clearer" --tone casual --target en --native zh-Hans
pl fix "I has three branch to merge" --mode correct           # 只改错
printf '%s\n' 'please split this function' | pl fix - --json  # 从 stdin 读，输出 JSON
```

- `--tone agent`（默认）写成给 coding agent 的简洁、祈使式的指令；`--tone casual` 写成日常说法。
- `--mode polish`（默认）改写输入；`--mode correct` 对已经是目标语言的文本只纠正拼写、语法和用词错误（其他输入照常翻译）。在我们的评测里，这个模式只有 `gemini-3.8-flash` 达到了评分标准。
- `--formality formal|informal`（或 `config.toml` 顶层的 `formality`，默认 `formal`）只在 `--tone casual` 下、目标语言在语法上区分正式与非正式（如德语、法语、西班牙语、日语、韩语）、且输入不是目标语言时生效。

### 用 `pl explain` 解释

```bash
pl explain "connection pool exhausted" --target zh-Hans
pl explain "connection pool exhausted" --context agent-output.txt --deep vocab --deep domain
pl explain 'git rebase -i --autosquash origin/main'   # shell 命令，逐段解释
pl explain --doc < plan.md                            # 整篇文档，逐节解释
pl explain < agent-output.txt
pl explain "connection pool exhausted" --show-sent    # 同时打印发送的内容
```

- **Shell 命令**：逐段解释每个命令、选项、管道和重定向，并标出副作用。
- **多行的代码、diff 和报错堆栈**使用代码格式：译文只翻注释、字符串和其他不是你母语的文字，没有这类文字时不出译文；解释是写给审阅代码的人看的。
- **文档**：`--doc` 最多解释 60,000 个字符：先给要点，再说它要你决定或去做什么，然后逐节解释。不加 `--doc` 时，超过 20,000 个字符的输入会被拒绝。`--doc` 不能与 `--deep` 或 `--session` 的查询短语同时使用。
- **上下文与深入讲解**：`--context <file>`（或 `-` 表示 stdin）提供背景；可重复的 `--deep vocab|domain` 增加词汇和领域知识两节。输入文本和上下文不能都从 stdin 读。

使用 `compatible`（包括本地模型）时，上下文窗口由服务器决定，有些服务器会直接截断过长的输入而不报错，请把模型的上下文长度设得足够容纳整篇文档。

### 跟进 Claude Code、Codex 或 pi 会话

```bash
pl explain --session claude                   # 解释当前目录最近一条已完成的回复
pl explain --session codex "one-sided skip"   # 在会话里查一个短语
pl explain --doc --session claude             # 很长的最新回复，按文档解释
pl explain --digest --session claude          # 最新一条回复的简短摘要
pl session watch codex                        # 在 agent 旁边的终端里，为每条新回复出简短摘要
```

`--session claude|codex|pi[:ID]` 选择会话；`--session` 不能与 `--context` 同时使用。`pl session watch` 默认只打印简短摘要，加 `--full` 打印完整译文。`pl explain --digest` 为单条回复给出同样的摘要。

需要边生成边显示的工具可以用 `pl explain --stream-json`，它每行写一个 JSON 事件。其中 `field` 与 `item` 事件只是显示用的预览；只有最后一行的 `result` 事件带最终结果，与 `--json` 输出的对象相同。它不能与 `--json` 同时使用。

### 通用选项

| 选项 | 作用 |
|---|---|
| `--target`、`--native` | 本次运行的目标语言和母语（BCP 47） |
| `--provider`、`--model` | 提供商 ID 和模型 ID |
| `--json` | 输出一个 JSON 对象 |
| `--show-sent` | 在 stderr 打印发给提供商的内容 |
| `--no-glossary` | 不读取、不发送术语表 |
| `--no-color` | 关闭颜色 |
| `--verbose` | 在 stderr 写请求元数据 |

`fix` 和 `explain` 接受以上全部选项，文本可以作为参数传入，也可以从 stdin 读；`session watch` 接受除 `--json` 以外的全部选项。

### 术语表

保存个人术语表，让译法保持一致。条目使用配置里的目标语言和母语：

```bash
pl glossary add "backpressure" "背压" --note "slow producers when consumers fall behind"
pl glossary list --json
pl glossary remove "backpressure"
pl glossary export --anki > glossary.tsv
pl glossary path
pl fix --show-sent "处理背压"          # 显示发送了哪些条目
pl explain --no-glossary "backpressure"
```

- `fix`、`explain` 和 `session watch` 都接受 `--no-glossary`；在 `config.toml` 顶层设 `glossary = false` 可默认关闭。
- `fix` 和 `explain` 都不会自动添加条目。
- 术语表路径固定在你的主目录下，不跟随 `XDG_CONFIG_HOME`。
- Anki 导出只包含当前的语言对。每一行在 Anki 的 GUID 列里带一个稳定的 ID；按 Anki 导入文档的说法，它会用这个 ID 更新已有笔记，而不是重复添加。
- 已知限制：两种语言使用同一种文字时（如英语和法语），只在目标语言一侧匹配。

### 模型

每个内置模型都有推荐的推理强度和思考设置。这些设置和首字超时可以在配置文件的顶层或 `[models."<model id>"]` 下修改，也可以用命令行选项只对本次运行生效：

| 配置项 | 选项 | 取值 |
|---|---|---|
| `effort` | `--effort` | `minimal` 到 `max` |
| `thinking` | `--thinking` | `on` 或 `off` |
| `first_text_timeout` | `--first-text-timeout` | 秒，1–110，默认 30 |

可用的取值取决于模型；加载配置时 `pl` 会报告不支持的组合，`pl config show` 打印实际生效的值。

### 受保护的文本与输出

改写时，标识符、路径、选项、URL 和反引号括起的文本受保护。普通词语或短选项必须原样保留时，用反引号括起来。管道输出只在完整且有效后才写出；`--json` 输出一个结构化结果。

### 帮助与补全

```bash
pl fix --help
pl explain --help
pl --generate-completion-script zsh
```

Homebrew 会自动安装 shell 补全。

## Claude Code

Parlance 的 Claude Code mod 会在对话旁边的窗格里解释 Claude 的每条回复，`/parlance <phrase>` 则在窗格中查询会话里的短语。在 Claude Code 的输入框里安装：

```text
/plugin install parlance --marketplace zjlgdx/parlance
```

提示添加 marketplace 时回答 `y`，或先运行 `/plugin marketplace add zjlgdx/parlance`。这个 mod 在无终端环境下运行 `pl`，此时 `pl` 不读取钥匙串：请通过提供商的环境变量（在启动 Claude Code 的环境中设置）或 `api_key_cmd` 提供 Key。详见 [mod 的 README][claude-mod]。

## 隐私

没有 Parlance 服务器，没有遥测。请求只发往你配置的提供商地址。在 `fix`、`explain` 或 `session watch` 上加 `--show-sent` 可以查看发送的内容。

- **API Key** 来自环境变量、macOS 钥匙串（Linux 上没有）或 `api_key_cmd` 助手，从不写进配置文件。非交互和 SSH 下的请求不读钥匙串；这类调用请用提供商的环境变量或配置好的助手。`api_key_cmd` 不接收 stdin；它的 stdout 和 stderr 会被捕获且从不打印，所以需要经 stdin 或 stderr 交互的助手要在运行 `pl` 之前解锁。
- **`pl fix` 不对输入做秘密信息脱敏**（如密钥、密码、令牌）。它会去掉终端转义码，发送时把受保护的术语换成占位符，并在返回的改写里还原。不想让提供商收到的秘密信息，不要提交。
- **`pl explain` 在发送前对输入和上下文脱敏**。基于模式的脱敏可能漏掉不常见的格式；`--show-sent` 会在 stderr 打印脱敏后的文本。
- **你的术语表**是一个本地文件（`~/.config/parlance/glossary.jsonl`），只包含你保存的条目。只有与你解释或改写的文本匹配的条目会随请求发送。用 `--no-glossary` 或在 `config.toml` 里设 `glossary = false` 关闭。
- **会话**：`pl explain --session` 和 `pl session watch` 读取本地的 Claude Code、Codex 或 pi 会话记录，只发送问题和回复的文本，并做同样的秘密信息清理。
  - 不发送工具调用、工具结果、思考过程、识别出的注入系统文本和压缩摘要。不发送会话路径和 ID。
  - 会话附件最多包含最近的 1 MiB，在轮次边界处截断。
  - `pl explain --digest --session` 发送这条回复和之前最多 3,000 个字符的对话，不带会话附件，范围与 watch 默认的摘要相同。
  - watch 启动时自动发送最近一条已完成的回复，之后每条新回复都发送；一次解释还在进行时，只保留最新的一条新回复。没有用 `:ID` 固定会话时，它会跟随同一目录下后来启动的会话，也发送那个会话的回复。
- **Claude Code mod** 安装后、窗格显示在屏幕上时（正在显示，而不是藏在另一个窗格后面的标签页），会通过 `pl` 自动发送 Claude 主对话里每条已完成的回复，清理与排除规则相同；每个请求还带有该会话较早的问题和回复中的文本。不发送子 agent 的回复和被打断的轮次，解释只显示在窗格里。

## 参与贡献与许可证

开发与提交说明见 [Contributing][contributing]，首次贡献需签署 [Contributor License Agreement][cla]。贡献者保留版权，并授予维护者再许可的权利，包括用于闭源产品。

代码以 [GPL-3.0-or-later][license] 授权。Parlance 的名称、图标和吉祥物不在该许可证范围内，见 [Trademark policy][trademark]。

[claude-mod]: integrations/claude-code/README.md
[contributing]: CONTRIBUTING.md
[cla]: CLA.md
[license]: LICENSE
[trademark]: TRADEMARK.md
