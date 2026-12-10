import { atom, read, update } from 'claude-code'
import type {
  EngineInterface,
  HookStream,
  ProcessSpawnChunk,
  ProcessSpawnResult,
  Register,
} from 'claude-code'

import type { ParlanceView } from '../types'

const PANE = 'parlance'
const TITLE = 'Parlance'
const INSTALL =
  'Install the Parlance CLI with: brew install zjlgdx/tap/parlance. Its pl must come first on the PATH Claude Code was started with.'
const UPGRADE =
  'This pl is too old to read Claude Code sessions. Upgrade it with: brew upgrade parlance'
const LIVE = 'Upgrade pl for live digests: brew upgrade parlance'
const EMPTY = 'Nothing to explain in this reply.'

const IDLE =
  'Each reply is explained here as a short digest when Claude finishes a turn. /parlance <phrase> looks up a phrase from this session; /parlance --full explains the latest reply in full.'

const view = atom({ plugin: 'parlance', key: 'view' } as const, { kind: 'idle' }, {
  shape: 'view-2',
})

// One request at a time. A hot reload drops these and kills the child with the old module.
let generation = 0
let running: HookStream<ProcessSpawnChunk, ProcessSpawnResult> | undefined
// The latest main-loop answer, for `/parlance --full`. It is remembered as the turn arrives, also
// while the pane is hidden, so `--full` never explains an older reply as the latest one. It stays
// in memory and is sent only when `--full` asks for it.
let lastReply: string | undefined
// Set once a pl rejects `--stream-json` or `--digest`: every later request starts the old way.
let legacy = false

// `digest`: the reply on its own, as gist, asks and terms. `lookup`: the full explanation of a
// phrase or reply; without text, pl explains the latest reply in the session record.
type Request = { kind: 'digest' | 'lookup'; text?: string; subject: string }

type Explained = {
  translation?: unknown
  plain?: unknown
  terms?: unknown
}

type Digest = {
  gist?: unknown
  asks?: unknown
  terms?: unknown
}

// The Markdown and Text elements refuse control characters other than tab and newline.
function clean(text: string): string {
  return text
    .replace(/\u001b\[[0-?]*[ -/]*[@-~]/g, '')
    .replace(/\u001b\][^\u0007\u001b]*(\u0007|\u001b\\)?/g, '')
    .replace(/[\u0000-\u0008\u000b-\u001f\u007f-\u009f]/g, '')
}

function field(value: unknown): string {
  return typeof value === 'string' ? clean(value).trim() : ''
}

function cards(terms: unknown): string {
  const list = Array.isArray(terms) ? terms : []
  const lines = list.flatMap(term => {
    if (typeof term !== 'object' || term === null) return []
    const card = term as Record<string, unknown>
    const word = field(card.word)
    if (!word) return []
    const ipa = field(card.ipa)
    const meaning = field(card.meaning)
    const here = field(card.here)
    return [
      `- **${word}**${ipa ? ` ${ipa}` : ''}${meaning ? `: ${meaning}` : ''}${here ? `\n  ${here}` : ''}`,
    ]
  })
  return lines.length > 0 ? ['**Terms**', ...lines].join('\n') : ''
}

function toMarkdown(result: Explained): string {
  const translation = field(result.translation)
  const plain = field(result.plain)
  return [translation, plain && `**Plain:** ${plain}`, cards(result.terms)]
    .filter(Boolean)
    .join('\n\n')
}

// The gist as a paragraph, each ask on its own `→` line, then the term cards.
function digestMarkdown(result: Digest): string {
  const asks = (Array.isArray(result.asks) ? result.asks : []).map(field).filter(Boolean)
  return [field(result.gist), asks.map(ask => `→ ${ask}`).join('\n'), cards(result.terms)]
    .filter(Boolean)
    .join('\n\n')
}

// Lines pl writes on stderr that report progress or a notice, never why it failed.
const NOTICES = [
  /^pl: using .* session /,
  /^pl: Keychain skipped in non-interactive mode\./,
  /^pl: Keychain (access denied|is locked); continuing key lookup\./,
  /^pl: model .* has no profile in preset /,
  /^pl: .* contains \d+ unknown field\(s\); ignored\./,
  /^pl: a PEM block was redacted from the text sent/,
  /^pl: the translation repeated the input unchanged; retrying without the conversation\./,
]

function lastDiagnostic(stderr: string): string | undefined {
  const lines = stderr.split('\n').map(line => clean(line).trim())
  return lines
    .filter(line => line.startsWith('pl: ') && !NOTICES.some(notice => notice.test(line)))
    .pop()
}

function parse(text: string): Record<string, unknown> | undefined {
  try {
    const value: unknown = JSON.parse(text)
    return typeof value === 'object' && value !== null && !Array.isArray(value)
      ? (value as Record<string, unknown>)
      : undefined
  } catch {
    return undefined
  }
}

// What the pane shows for a pl run that ended on its own. Text elements draw these messages as written.
// `answer` is the `--json` object, or the `result` line of a stream; `streamed` says pl wrote events.
function outcome(
  subject: string,
  code: number | null,
  answer: string,
  stderr: string,
  streamed: boolean,
): ParlanceView {
  // An older pl rejects the option in ArgumentParser's words, before it writes any `pl:` line.
  if (code === 64 && stderr.includes("Unknown option '--session'")) {
    return { kind: 'failed', message: UPGRADE }
  }
  const json = parse(answer)
  if (code === 0 && json?.status === 'ok' && typeof json.result === 'object' && json.result) {
    // An empty digest is an answer: the reply had nothing worth explaining.
    if (json.mode === 'digest') {
      return { kind: 'done', subject, markdown: digestMarkdown(json.result as Digest), digest: true }
    }
    const markdown = toMarkdown(json.result as Explained)
    if (markdown) return { kind: 'done', subject, markdown, digest: false }
  }
  const said = lastDiagnostic(stderr)
  if (said) return { kind: 'failed', message: said }
  const ended = code === null ? 'on a signal' : `exit ${code}`
  // Parlance's pl answered (an interrupt writes an `aborted` object and no diagnostic line; a
  // stream that ends before its `result` was stopped).
  if (json?.command === 'explain' || streamed) {
    return { kind: 'failed', message: `pl ended (${ended}) without an explanation.` }
  }
  // macOS ships an unrelated /usr/bin/pl; it answers with neither JSON nor a `pl:` line.
  return { kind: 'failed', message: `pl ended (${ended}) without a Parlance result. ${INSTALL}` }
}

function show($: EngineInterface, mine: number, next: ParlanceView): Promise<unknown> {
  return update($, view, current => (mine === generation ? next : current))
}

function argv(id: string, request: Request, old: boolean): string[] {
  const text = request.text === undefined ? [] : ['--', request.text]
  if (old) return ['pl', 'explain', '--session', `claude:${id}`, '--json', ...text]
  const digest = request.kind === 'digest' ? ['--digest'] : []
  return ['pl', 'explain', ...digest, '--stream-json', '--session', `claude:${id}`, ...text]
}

// The parts of a stream that have arrived, by event: `field` values and `item` lists.
type Draft = { fields: Record<string, unknown>; items: Record<string, unknown[]> }

function preview(draft: Draft, digest: boolean): string {
  const parts = { ...draft.fields, ...draft.items }
  return digest ? digestMarkdown(parts) : toMarkdown(parts)
}

type Ran = {
  code: number | null
  stderr: string
  // The `--json` object, or the stream's `result` line.
  answer: string
  streamed: boolean
  markdown: string
}

// Runs one pl, the old way (`--json`) or the new one (`--stream-json`), and reads it to its end,
// drawing each preview as it arrives. Undefined when pl did not start; the pane already says why.
// The way decides how stdout is read: TEXT after `--` can spell an option.
async function run(
  $: EngineInterface,
  mine: number,
  id: string,
  request: Request,
  old: boolean,
): Promise<Ran | undefined> {
  const streaming = !old
  const child = $.process.spawn({ argv: argv(id, request, old) })
  running = child
  let stdout = ''
  let stderr = ''
  let pending = ''
  let answer = ''
  let streamed = false
  let draft: Draft = { fields: {}, items: {} }
  let markdown = ''

  // One event line. Unknown types and lines that are not events are skipped.
  const take = async (line: string) => {
    const event = parse(line)
    if (typeof event?.type !== 'string') return
    streamed = true
    const name = event.name
    if (event.type === 'result') {
      answer = line
      return
    } else if (event.type === 'reset') {
      draft = { fields: {}, items: {} }
    } else if (event.type === 'field' && typeof name === 'string') {
      draft.fields[name] = event.value
    } else if (event.type === 'item' && typeof name === 'string' && typeof event.index === 'number') {
      const list = draft.items[name] ?? (draft.items[name] = [])
      list[event.index] = event.value
    } else {
      return
    }
    markdown = preview(draft, request.kind === 'digest')
    await show($, mine, { kind: 'running', subject: request.subject, markdown: markdown || undefined })
  }

  let ended: ProcessSpawnResult
  try {
    for await (const piece of child) {
      if (piece.stream === 'stderr') {
        stderr += piece.text
      } else if (!streaming) {
        stdout += piece.text
      } else {
        // A line may span two pieces, and one piece may hold several lines.
        pending += piece.text
        let end: number
        while ((end = pending.indexOf('\n')) !== -1) {
          const line = pending.slice(0, end)
          pending = pending.slice(end + 1)
          await take(line)
        }
      }
    }
    if (pending) await take(pending)
    ended = await child.result
  } catch (error) {
    // The first pull rejects when `pl` cannot start: not on PATH, or not executable.
    const why = error instanceof Error ? clean(error.message).trim() : ''
    await show($, mine, {
      kind: 'failed',
      message: `Could not start pl${why ? ` (${why})` : ''}. ${INSTALL}`,
    })
    return undefined
  } finally {
    if (running === child) running = undefined
  }
  return { code: ended.code, stderr, answer: streaming ? answer : stdout, streamed, markdown }
}

// A pl from before `--digest` and `--stream-json` rejects them before it writes any `pl:` line.
function predates(ran: Ran): boolean {
  return (
    ran.code === 64 &&
    (ran.stderr.includes("Unknown option '--stream-json'") ||
      ran.stderr.includes("Unknown option '--digest'"))
  )
}

async function explain($: EngineInterface, mine: number, request: Request) {
  await show($, mine, { kind: 'running', subject: request.subject })
  const id = await $.session.id()
  if (mine !== generation) return

  // The fallback depends on the way this run went, not on what another request found since.
  const old = legacy
  let ran = await run($, mine, id, request, old)
  // A replaced request ends here: the request that replaced it finds an old pl on its own.
  if (!ran || mine !== generation) return
  if (!old && predates(ran)) {
    legacy = true
    ran = await run($, mine, id, request, true)
    if (!ran) return
  }
  const next = outcome(request.subject, ran.code, ran.answer, ran.stderr, ran.streamed)
  // A failure keeps the preview that had arrived, with the reason under it.
  await show(
    $,
    mine,
    next.kind === 'failed' && ran.markdown
      ? { ...next, subject: request.subject, markdown: ran.markdown }
      : next,
  )
}

// Requests are numbered when their event arrives, before any await, so one that resumes late
// never replaces a request that arrived after it.
let arrivals = 0
let latestStarted = 0

// Starts a request in place of the one running. The loop outlives the hook that started it.
function start($: EngineInterface, request: Request, arrival: number): void {
  if (arrival < latestStarted) return
  latestStarted = arrival
  const mine = ++generation
  const previous = running
  running = undefined
  // return() on the stream kills the child; the value it is handed is not read.
  previous?.return({ code: null, signal: null }).catch(() => undefined)
  explain($, mine, request)
    .catch(error =>
      show($, mine, {
        kind: 'failed',
        message: `Parlance could not run: ${error instanceof Error ? clean(error.message) : 'unknown error'}`,
      }),
    )
    .catch(() => undefined)
}

function quote(phrase: string): string {
  const short = phrase.length > 80 ? `${phrase.slice(0, 79)}…` : phrase
  return `“${clean(short)}”`
}

export const register: Register = on => {
  on('session.start', async ($, e, next) => {
    await $.command.register({
      name: 'parlance',
      description: 'Look up a phrase from this session in the Parlance pane',
      argumentHint: '[phrase | --full]',
      immediate: true,
    })
    // Unasked, the engine places the pane only on a wide enough terminal.
    if (e.isInteractive) void $.ui.open({ id: PANE, title: TITLE })

    return next(e)
  })

  // Only main-loop answers, and only while the pane is on screen: closing it pauses the mod.
  on('turn.complete', async ($, e, next) => {
    const arrival = ++arrivals
    const eligible = e.agentId === undefined && e.reason === 'answer' && e.answer.trim() !== ''
    if (eligible) lastReply = e.answer
    const done = await next(e)
    if (eligible) {
      const panes = await $.ui.panes()
      // A placed pane can sit as a tab behind another one; only the shown pane is on screen.
      const onScreen = panes.some(pane => pane.id === PANE && pane.isPlaced && pane.isShown)
      if (onScreen) start($, { kind: 'digest', text: e.answer, subject: 'Latest reply' }, arrival)
    }

    return done
  })

  // The answer is `{}`: a command's text would reach Claude, so the result goes to the pane alone.
  on('command.run', { command: 'parlance' }, async ($, e) => {
    const arrival = ++arrivals
    await $.ui.open({ id: PANE, title: TITLE })
    const phrase = e.args.trim()
    if (phrase === '--full') {
      start($, { kind: 'lookup', text: lastReply, subject: 'Latest reply, in full' }, arrival)
    } else if (phrase) {
      start($, { kind: 'lookup', text: phrase, subject: quote(phrase) }, arrival)
    }

    return {}
  })

  on('ui.render', { component: 'Pane', requestId: PANE }, async ($, e) => {
    const { Box, Text, Markdown } = $.ui.resolve(e)
    const now = await read($, view)

    return (
      <Box flexDirection="column">
        {now.kind === 'idle' && <Text dimColor>{IDLE}</Text>}
        {now.kind === 'running' && <Text dimColor>{now.subject}: explaining…</Text>}
        {now.kind === 'running' && now.markdown ? <Markdown text={now.markdown} /> : null}
        {now.kind === 'done' && <Text dimColor>{now.subject}</Text>}
        {now.kind === 'done' && now.markdown ? <Markdown text={now.markdown} /> : null}
        {now.kind === 'done' && !now.markdown && <Text dimColor>{EMPTY}</Text>}
        {now.kind === 'done' && legacy && <Text dimColor>{LIVE}</Text>}
        {now.kind === 'failed' && now.subject ? <Text dimColor>{now.subject}</Text> : null}
        {now.kind === 'failed' && now.markdown ? <Markdown text={now.markdown} /> : null}
        {now.kind === 'failed' && <Text color="error">{now.message}</Text>}
      </Box>
    )
  })
}
