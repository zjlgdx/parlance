<p align="center">
  <img src="https://raw.githubusercontent.com/zjlgdx/parlance/main/Mascot.png" alt="Parlance parrot" width="120" height="120">
</p>

<h1 align="center">Parlance</h1>

<p align="center">Read and write the language of coding agents.</p>

<p align="center">English · <a href="README.zh-Hans.md">简体中文</a></p>

<p align="center">
  <a href="#install">Install</a> ·
  <a href="#set-up">Set up</a> ·
  <a href="#use">Use</a> ·
  <a href="#claude-code">Claude Code</a> ·
  <a href="#privacy">Privacy</a> ·
  <a href="https://parlance.work/en/">Parlance for Mac</a>
</p>

`pl` is a free, open-source CLI for macOS and Linux that works between you and your coding agent:

- **`pl fix`** rewrites a prompt into natural wording in the language you use with your agent.
- **`pl explain`** translates and explains the agent's output in your own language, with optional context and deeper explanations. Input can be a sentence, a shell command, code, a whole document, or the latest reply of a Claude Code, Codex or pi session.

It uses two languages: the **target** language you write to agents in (default English) and your **native** language (default Chinese). Set `target_language` and `native_language` to any BCP 47 tag, such as `de` or `ja`. Bring your own model provider and API key.

Parlance for Mac is a separate paid, proprietary app on the same core: global shortcuts in any app, floating panels that paste the result back into the field you were typing in, and explanations of on-screen text you cannot select. See [parlance.work](https://parlance.work/en/).

## Install

```bash
brew install zjlgdx/tap/parlance
pl --version
```

Homebrew installs a prebuilt universal binary (Apple silicon and Intel). It requires:

- **macOS 14 or later**
- **Command Line Tools**, which Homebrew's own installer sets up. Xcode is not needed.

Without Homebrew, download the binary from the [release page](https://github.com/zjlgdx/parlance/releases/latest) with `curl`, check it, and put `pl` on your `PATH` (replace `VERSION`, for example `0.7.1`):

```bash
curl -fLO https://github.com/zjlgdx/parlance/releases/download/vVERSION/pl-VERSION-macos-universal.tar.gz &&
curl -fLO https://github.com/zjlgdx/parlance/releases/download/vVERSION/pl-VERSION-macos-universal.tar.gz.sha256 &&
shasum -a 256 -c pl-VERSION-macos-universal.tar.gz.sha256 &&
mkdir -p ~/.local/bin && tar -xzf pl-VERSION-macos-universal.tar.gz -C ~/.local/bin pl
```

Download with `curl`, not a browser: a browser marks the file as downloaded from the internet, and macOS then refuses to run it.

> [!NOTE]
> If `pl` runs Apple's plist utility instead, a terminal opened before the install may still remember that old location: run `rehash` (zsh) or `hash -r` (bash), or open a new terminal. If it still happens, check `which pl`: Homebrew's `bin` directory must precede `/usr/bin` in `PATH`. Follow Homebrew's `brew shellenv` setup instructions for your shell.

On Linux, build from source with Swift 6.2 or later from [swift.org](https://www.swift.org/install/linux/); there are no Linux binaries or packages.

```bash
git clone https://github.com/zjlgdx/parlance.git
cd parlance
swift build -c release
install -D -m 0755 .build/release/pl ~/.local/bin/pl
```

Linux has no Keychain, so `pl auth set` does not work there: give `pl` the key through the provider's environment variable or `api_key_cmd`.

## Set up

1. **Store an API key** in Keychain, from an interactive terminal. `auth set` reads the key without echo and does not send a verification request. On Linux, set the provider's environment variable (such as `DEEPSEEK_API_KEY`) or configure `api_key_cmd` instead.

   ```bash
   pl auth set --provider deepseek
   pl auth status --provider deepseek
   ```

2. **Create the configuration file** at the path `pl config path` prints, to select a provider and languages. `pl` does not write that file.

   ```bash
   pl config path
   ```

   ```toml
   provider = "deepseek"
   target_language = "en"
   native_language = "zh-Hans"
   tone = "agent"
   ```

   Provider IDs are `deepseek`, `gemini`, `openai`, `claude`, and `compatible`. For `compatible`, configure `base_url` and `model` under `[providers.compatible]`.

3. **Check** what `pl` will use:

   ```bash
   pl config show
   ```

Command-line options override configuration. `auth status` and `config show` report key sources without displaying keys or executing key helpers.

## Use

### Rewrite with `pl fix`

```bash
pl fix "帮我把这个函数拆开，太长了"                           # into your target language
pl fix "make this clearer" --tone casual --target en --native zh-Hans
pl fix "I has three branch to merge" --mode correct           # fix mistakes only
printf '%s\n' 'please split this function' | pl fix - --json  # from stdin, as JSON
```

- `--tone agent` (the default) writes concise, imperative instructions for a coding agent; `--tone casual` writes everyday wording.
- `--mode polish` (the default) rewrites the input; `--mode correct` fixes only spelling, grammar and wrong words in text already in the target language (other input is translated). In our evaluation no model met the scoring bar for it reliably: it can miss mistakes or reword the input.
- `--formality formal|informal` (or top-level `formality` in `config.toml`, default `formal`) applies only with `--tone casual`, for a target language that marks formality in its grammar (such as German, French, Spanish, Japanese or Korean), when the input is not already in the target language.

### Explain with `pl explain`

```bash
pl explain "connection pool exhausted" --target zh-Hans
pl explain "connection pool exhausted" --context agent-output.txt --deep vocab --deep domain
pl explain 'git rebase -i --autosquash origin/main'   # a shell command, part by part
pl explain --doc < plan.md                            # a whole document, section by section
pl explain < agent-output.txt
pl explain "connection pool exhausted" --show-sent    # also print what is sent
```

- **Shell commands** are explained part by part: each command, option, pipe and redirection, with side effects marked.
- **Code, diffs and stack traces** spanning several lines get a code format: the translation covers only comments, strings and other text not already in your native language, and is left out when there is none; the explanation is written for someone reviewing the code.
- **Documents**: `--doc` explains up to 60,000 characters: a short gist, what it asks you to decide or do, then each section. Without `--doc`, input over 20,000 characters is refused. `--doc` cannot be combined with `--deep` or with a `--session` lookup phrase.
- **Context and depth**: `--context <file>` (or `-` for stdin) adds background; repeatable `--deep vocab|domain` adds vocabulary and domain sections. Input text and context cannot both consume stdin.

With `compatible`, including local models, the server decides the context window and some servers cut longer input without an error: set your model's context length large enough to hold the whole document.

### Follow a Claude Code, Codex or pi session

```bash
pl explain --session claude                   # explain the latest completed reply here
pl explain --session codex "one-sided skip"   # look up a phrase in the session
pl explain --doc --session claude             # a long latest reply, as a document
pl explain --digest --session claude          # a short digest of the latest reply
pl session watch codex                        # digest each new reply, in a terminal beside the agent
```

`--session claude|codex|pi[:ID]` picks the session; `--session` and `--context` cannot be combined. `pl session watch` prints a short digest by default; `--full` prints the full translation. `pl explain --digest` gives the same digest for one reply.

For tools that show an explanation as it arrives, `pl explain --stream-json` writes one JSON event per line. Its `field` and `item` events are display-only previews; only the last line, the `result` event, carries the final result, the same object `--json` prints. It cannot be combined with `--json`.

### Common options

| Option | Effect |
|---|---|
| `--target`, `--native` | Target and native language (BCP 47) for this run |
| `--provider`, `--model` | Provider ID and model ID |
| `--json` | Write one JSON object |
| `--show-sent` | Print on stderr what is sent to the provider |
| `--no-glossary` | Do not read or send the glossary |
| `--no-color` | Disable color |
| `--verbose` | Write request metadata to stderr |

`fix` and `explain` accept all of these and take text arguments or stdin; `session watch` accepts them all except `--json`.

### Glossary

Save a personal glossary for consistent translations. Entries use the target and native languages in your config:

```bash
pl glossary add "backpressure" "背压" --note "slow producers when consumers fall behind"
pl glossary list --json
pl glossary remove "backpressure"
pl glossary export --anki > glossary.tsv
pl glossary path
pl fix --show-sent "处理背压"          # shows which entries were sent
pl explain --no-glossary "backpressure"
```

- `fix`, `explain`, and `session watch` accept `--no-glossary`; set top-level `glossary = false` in `config.toml` to disable it by default.
- Neither `fix` nor `explain` adds entries automatically.
- The glossary path is fixed under your home directory and does not follow `XDG_CONFIG_HOME`.
- Anki export includes only the current language pair. Each row carries a stable ID in Anki's GUID column; Anki's import documentation says it uses this ID to update an existing note instead of adding a duplicate.
- Known limitation: language pairs that use the same script (such as English and French) match only on the target-language side.

### Models

Each built-in model starts with a recommended reasoning effort and thinking setting. Change these, or the first-text timeout, in the configuration file, at the top level or under `[models."<model id>"]`, or for one run on the command line:

| Setting | Option | Values |
|---|---|---|
| `effort` | `--effort` | `minimal` to `max` |
| `thinking` | `--thinking` | `on` or `off` |
| `first_text_timeout` | `--first-text-timeout` | seconds, 1–110, default 30 |

Accepted values depend on the model; `pl` reports an unsupported combination when the configuration loads, and `pl config show` prints the effective values.

### Protected text and output

Identifiers, paths, flags, URLs, and backtick-delimited text are protected during rewriting. Put ordinary words or short flags in backticks when they must remain unchanged. Piped output is emitted only after it is complete and valid; `--json` emits one structured result.

### Help and completions

```bash
pl fix --help
pl explain --help
pl --generate-completion-script zsh
```

Homebrew installs shell completions automatically.

## Claude Code

A Claude Code mod explains each of Claude's replies in a pane beside the chat, and `/parlance <phrase>` looks up a phrase from the session there. Install it at the Claude Code prompt:

```text
/plugin install parlance --marketplace zjlgdx/parlance
```

Answer `y` to add the marketplace, or add it first with `/plugin marketplace add zjlgdx/parlance`. The mod runs `pl` without a terminal, so `pl` does not read Keychain there: give it the key through the provider's environment variable, set where Claude Code starts, or through `api_key_cmd`. See the [mod's README][claude-mod].

## Privacy

There is no Parlance server and no telemetry. Requests go to the provider endpoint you configure. Use `--show-sent` on `fix`, `explain` or `session watch` to see what is sent.

- **API keys** come from an environment variable, macOS Keychain (not on Linux), or an `api_key_cmd` helper, and are never written to the configuration file. Noninteractive and SSH requests skip Keychain reads; use the provider's environment variable or a configured helper for those calls. `api_key_cmd` receives no stdin; its stdout and stderr are captured and never printed, so unlock helpers that require stdin or stderr interaction before running `pl`.
- **`pl fix` does not redact secrets** from its input. It removes terminal escape codes, replaces protected terms with placeholders when sending, and restores those terms in the returned rewrite. Avoid submitting secrets you do not want the provider to receive.
- **`pl explain` redacts** its input and context before sending. Pattern-based redaction can miss unusual formats; `--show-sent` prints the redacted text on stderr.
- **Your glossary** is a local file (`~/.config/parlance/glossary.jsonl`) holding only entries you save. Only entries matching the text you explain or rewrite are sent with the request. Turn it off with `--no-glossary` or `glossary = false` in `config.toml`.
- **Sessions**: `pl explain --session` and `pl session watch` read local Claude Code, Codex or pi session records and send only question and reply text, with the same secret scrubbing.
  - Tool calls, tool results, thinking, recognized injected system text and compacted summaries are excluded. Session paths and IDs are not sent.
  - Session attachments contain at most the latest 1 MiB, cut at turn boundaries.
  - `pl explain --digest --session` sends the reply and up to 3,000 characters of earlier conversation, without session attachments, the same scope as watch's default digest.
  - Watch automatically sends the latest completed reply at start and each new reply; while an explanation runs, only the newest new reply is kept. Without a `:ID` pin it follows a session started later in the same directory and sends that session’s replies too.
- **The Claude Code mod**, while installed and its pane is on screen (shown, not a tab behind another pane), sends each completed reply of Claude's main conversation automatically, through `pl` with the same scrubbing and exclusions; each request also carries text from the session's earlier questions and replies. Subagent replies and interrupted turns are not sent, and the explanation is drawn only in the pane.

## Contribute and license

See [Contributing][contributing] for development and submission instructions, and the [Contributor License Agreement][cla] for signing your first contribution. Contributors retain their copyright and grant the maintainer relicensing rights, including for proprietary products.

The code is licensed under [GPL-3.0-or-later][license]. The Parlance name, icon, and mascot are not covered by that license; see the [Trademark policy][trademark].

[claude-mod]: integrations/claude-code/README.md
[contributing]: CONTRIBUTING.md
[cla]: CLA.md
[license]: LICENSE
[trademark]: TRADEMARK.md
