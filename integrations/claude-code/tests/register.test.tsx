import { expect, mock, test } from 'claude-code/testing'
import type { On, ProcessSpawnChunk, ProcessSpawnResult, TurnCompleteInput } from 'claude-code'

// Every `pl` here is a fake: the test's `process.spawn` hook stands for the engine.

const PANE = {
  plugin: 'parlance',
  component: 'Pane',
  requestId: 'parlance',
  props: {
    title: 'Parlance',
    isFocused: false,
    bodyColumns: 60,
    placement: 'dock',
    scroll: { offset: 0, bodyRows: 30 },
    view: {},
  },
} as const

const ANSWER = 'The fix uses a one-sided skip.'
const LIVE = 'Upgrade pl for live digests: brew upgrade parlance'
const QUICK = {
  translation: '修复用了单侧跳过。',
  plain: '只在一边跳过检查。',
  terms: [
    { word: 'one-sided skip', ipa: null, meaning: '单侧跳过', here: '这里指只跳过左边' },
    { word: 'fix', ipa: '/fɪks/', meaning: '修复', here: '本轮的改动' },
  ],
}
// What an older `pl explain --json` writes: one object, no `type`.
const RESULT = JSON.stringify({
  schema: 1,
  command: 'explain',
  status: 'ok',
  result: {
    translation: '修复用了单侧跳过。',
    plain: '只在一边跳过检查。',
    terms: [
      { word: 'one-sided skip', ipa: null, meaning: '单侧跳过', here: '这里指只跳过左边' },
      { word: 'fix', ipa: '/fɪks/', meaning: '修复', here: '本轮的改动' },
    ],
    vocab: null,
    domain: null,
  },
  error: null,
})

const DIGEST = {
  gist: '修复只在一边跳过检查。',
  asks: ['跑一遍测试。', '确认右边不受影响。'],
  terms: [{ word: 'one-sided skip', ipa: null, meaning: '单侧跳过', here: '这里指只跳过左边' }],
}

// One `--stream-json` line: what a current pl writes.
const event = (value: Record<string, unknown>) => JSON.stringify(value) + '\n'
const start = (mode: 'digest' | 'quick') =>
  event({ type: 'start', schema: 1, command: 'explain', mode, provider: 'deepseek', model: 'm' })
const field = (name: string, value: unknown) => event({ type: 'field', name, value })
const item = (name: string, index: number, value: unknown) =>
  event({ type: 'item', name, index, value })
const result = (mode: 'digest' | 'quick', body: unknown, error: unknown = null) =>
  event({
    type: 'result',
    schema: 1,
    command: 'explain',
    mode,
    status: error ? 'error' : 'ok',
    result: body,
    error,
  })

// The whole stream of a digest run, every line in its own piece.
const digestStream = (body = DIGEST) => [
  start('digest'),
  ...(body.gist ? [field('gist', body.gist)] : []),
  ...body.asks.map((ask, index) => item('asks', index, ask)),
  ...body.terms.map((term, index) => item('terms', index, term)),
  result('digest', { glossary: [], ...body }),
]
const quickStream = (body = QUICK) => [
  start('quick'),
  field('translation', body.translation),
  field('plain', body.plain),
  ...body.terms.map((term, index) => item('terms', index, term)),
  result('quick', { glossary: [], ...body, command: null, vocab: null, domain: null }),
]

const DIGEST_ARGV = (text?: string) => [
  'pl',
  'explain',
  '--digest',
  '--stream-json',
  '--session',
  'claude:s-1',
  ...(text === undefined ? [] : ['--', text]),
]
const QUERY_ARGV = (text?: string) => [
  'pl',
  'explain',
  '--stream-json',
  '--session',
  'claude:s-1',
  ...(text === undefined ? [] : ['--', text]),
]
const OLD_ARGV = (text?: string) => [
  'pl',
  'explain',
  '--session',
  'claude:s-1',
  '--json',
  ...(text === undefined ? [] : ['--', text]),
]

// Whether argv passes `option` as an option: TEXT after `--` can look like one.
const has = (argv: readonly string[], option: string) =>
  argv.slice(0, argv.includes('--') ? argv.indexOf('--') : argv.length).includes(option)

type Run = { chunks: ProcessSpawnChunk[]; code: number | null }
type Spawned = { argv: readonly string[] }

// A child the test feeds piece by piece. `send` resolves once the mod asks for the next piece,
// that is after it has handled this one; `end` ends the child with an exit code.
function pipe() {
  const queue: (ProcessSpawnChunk | { end: number | null })[] = []
  let wake = () => {}
  let asked = () => {}
  const push = (entry: ProcessSpawnChunk | { end: number | null }) => {
    const handled = new Promise<void>(resolve => (asked = resolve))
    queue.push(entry)
    wake()
    return handled
  }
  return {
    send: (text: string) => push({ stream: 'stdout', text }),
    end: (code: number | null) => void push({ end: code }),
    async next() {
      while (queue.length === 0) {
        asked()
        await new Promise<void>(resolve => (wake = resolve))
      }
      return queue.shift()!
    },
  }
}
type Pipe = ReturnType<typeof pipe>

// The engine beneath the plugin: a session `s-1` whose pane is open, and `pl` answering `run`.
function engine(
  on: On,
  run: (argv: readonly string[]) => Run | Pipe | 'cannot start',
  pane:
    | 'shown'
    | 'behind another tab'
    | 'waiting'
    | 'closed'
    | (() => 'shown' | 'behind another tab' | 'closed') = 'shown',
  panesAnswered: Promise<void> = Promise.resolve(),
  turnAnswered: Promise<void> = Promise.resolve(),
) {
  const spawned: Spawned[] = []
  const opened: string[] = []
  on('command.register', (_, e) => ({ value: { command: e.name } }))
  on('ui.open', (_, e) => {
    opened.push(e.id)
    return { value: { isPlaced: true } }
  })
  on('ui.panes', async () => {
    await panesAnswered
    const state = typeof pane === 'function' ? pane() : pane
    return {
      value:
        state === 'closed'
          ? []
          : [
              {
                id: 'parlance',
                title: 'Parlance',
                isShown: state === 'shown',
                isFocused: false,
                isPlaced: state === 'shown' || state === 'behind another tab',
              },
            ],
    }
  })
  on('session.id', () => ({ value: 's-1' }))
  on('session.start', (_, e) => ({ cwd: e.cwd }))
  on('turn.complete', async (_, e) => {
    await turnAnswered
    return { text: e.answer }
  })
  on('process.spawn', async function* (_, e) {
    spawned.push({ argv: e.argv })
    const answer = run(e.argv)
    // A call on `$` is answered `{ value }`; a child that cannot start, `{ deny }`.
    if (answer === 'cannot start') return { deny: 'spawn pl ENOENT' }
    if ('next' in answer) {
      for (;;) {
        const piece = await answer.next()
        if ('end' in piece) return { value: { code: piece.end, signal: null } }
        yield piece
      }
    }
    for (const chunk of answer.chunks) yield chunk
    const ended: ProcessSpawnResult = { code: answer.code, signal: null }
    return { value: ended }
  })
  return Object.assign(spawned, { opened })
}

const turn = (fields: Partial<TurnCompleteInput> = {}) =>
  ({
    answer: ANSWER,
    durationMs: 1,
    isAborted: false,
    turnId: 't-1',
    reason: 'answer',
    ...fields,
  }) as TurnCompleteInput

// The person typing `/parlance <args>` at a fullscreen terminal.
const typed = (args: string) =>
  ({
    command: 'parlance',
    args,
    origin: { kind: 'composer' },
    presentation: { isFullscreen: true, columns: 160 },
  }) as const

const stdout = (text: string): ProcessSpawnChunk => ({ stream: 'stdout', text })
const stderr = (text: string): ProcessSpawnChunk => ({ stream: 'stderr', text })

const markdown = async (ui: { find: (q: { type: string }) => Promise<{ text?: string } | undefined> }) =>
  (await ui.find({ type: 'Markdown' }))?.text ?? ''

test('a completed reply is explained in the pane as a digest, on every surface', async ($, on) => {
  const clock = mock.clock(on)
  const spawned = engine(on, () => ({
    chunks: [stderr('pl: using Claude Code session s-1… (prompts: 1)\n'), ...digestStream().map(stdout)],
    code: 0,
  }))
  await $.session.start({ cwd: '/', surface: 'terminal', isInteractive: true })
  await $.turn.complete(turn())
  await clock.settle()

  expect([...spawned]).toEqual([{ argv: DIGEST_ARGV(ANSWER) }])
  expect(spawned.opened).toEqual(['parlance'])
  for (const surface of ['terminal', 'desktop', 'vscode', 'mobile'] as const) {
    const ui = await $.ui.mount({ ...PANE, surface })
    expect(await markdown(ui)).toBe(
      '修复只在一边跳过检查。\n\n→ 跑一遍测试。\n→ 确认右边不受影响。\n\n**Terms**\n- **one-sided skip**: 单侧跳过\n  这里指只跳过左边',
    )
    expect((await ui.find({ type: 'Text', text: 'Latest reply' }))?.text).toBe('Latest reply')
    expect(await ui.find({ type: 'Text', text: /Upgrade pl/ })).toBeUndefined()
    await ui.unmount()
  }
})

test('a line split across pieces and several lines in one piece are both read', async ($, on) => {
  const clock = mock.clock(on)
  const child = pipe()
  engine(on, () => child)
  await $.turn.complete(turn())
  const ui = await $.ui.mount({ ...PANE, surface: 'terminal' })
  const gist = field('gist', DIGEST.gist)
  const cut = gist.indexOf('一边')

  // The start line and half of the gist line, cut inside its value.
  await child.send(start('digest') + gist.slice(0, cut))
  expect(await markdown(ui)).toBe('')
  // The rest of the gist line, with both asks in the same piece.
  await child.send(gist.slice(cut) + item('asks', 0, DIGEST.asks[0]) + item('asks', 1, DIGEST.asks[1]))
  expect(await markdown(ui)).toBe('修复只在一边跳过检查。\n\n→ 跑一遍测试。\n→ 确认右边不受影响。')
  // The last line has no newline: it is read when the stream closes.
  child.send(result('digest', { glossary: [], ...DIGEST }).trimEnd())
  child.end(0)
  await clock.settle()
  expect((await ui.find({ type: 'Text', text: 'Latest reply' }))?.text).toBe('Latest reply')
  expect(await markdown(ui)).toContain('- **one-sided skip**: 单侧跳过')
  await ui.unmount()
})

// The pane waits for a running child to go quiet before it answers `find` (about half a second),
// so each step reads it once and the steps are split over two tests.
function piped(on: On) {
  const child = pipe()
  engine(on, () => child)
  return child
}

test('each event shows its preview while pl runs', async ($, on) => {
  const clock = mock.clock(on)
  const child = piped(on)
  await $.turn.complete(turn())
  const ui = await $.ui.mount({ ...PANE, surface: 'terminal' })
  const step = async (...lines: string[]) => {
    for (const line of lines) await child.send(line)
    return markdown(ui)
  }

  expect(await step(start('digest'), field('gist', DIGEST.gist))).toBe('修复只在一边跳过检查。')
  expect(await step(item('asks', 0, DIGEST.asks[0]))).toBe('修复只在一边跳过检查。\n\n→ 跑一遍测试。')
  expect(await step(item('terms', 0, DIGEST.terms[0]))).toBe(
    '修复只在一边跳过检查。\n\n→ 跑一遍测试。\n\n**Terms**\n- **one-sided skip**: 单侧跳过\n  这里指只跳过左边',
  )
  expect((await ui.find({ type: 'Text', text: /explaining/ }))?.text).toBe('Latest reply: explaining…')
  child.send(result('digest', { glossary: [], gist: DIGEST.gist, asks: DIGEST.asks.slice(0, 1), terms: DIGEST.terms }))
  child.end(0)
  await clock.settle()
  expect(await ui.find({ type: 'Text', text: /explaining/ })).toBeUndefined()
  expect((await ui.find({ type: 'Text', text: 'Latest reply' }))?.text).toBe('Latest reply')
  await ui.unmount()
})

test('reset clears the preview, and later events draw on an empty one', async ($, on) => {
  const clock = mock.clock(on)
  const child = piped(on)
  await $.turn.complete(turn())
  const ui = await $.ui.mount({ ...PANE, surface: 'terminal' })
  const step = async (...lines: string[]) => {
    for (const line of lines) await child.send(line)
    return markdown(ui)
  }

  expect(await step(start('digest'), field('gist', DIGEST.gist), item('asks', 0, DIGEST.asks[0]))).toBe(
    '修复只在一边跳过检查。\n\n→ 跑一遍测试。',
  )
  expect(await step(event({ type: 'reset', reason: 'copy_retry' }))).toBe('')
  expect(
    await step(event({ type: 'later', note: 'a type this mod does not know' }), field('gist', '重来的要点。')),
  ).toBe('重来的要点。')
  child.end(0)
  await clock.settle()
  await ui.unmount()
})

for (const ended of [0, null] as const) {
  test(`a stream that ends (${ended === null ? 'on a signal' : 'exit 0'}) without a result shows no result`, async ($, on) => {
    const clock = mock.clock(on)
    engine(on, () => ({ chunks: [stdout(start('digest')), stdout(field('gist', DIGEST.gist))], code: ended }))
    await $.turn.complete(turn())
    await clock.settle()

    const ui = await $.ui.mount({ ...PANE, surface: 'terminal' })
    expect(await ui.find({ type: 'Text', text: /explaining/ })).toBeUndefined()
    expect((await ui.find({ type: 'Text', text: /without an explanation/ }))?.text).toBe(
      `pl ended (${ended === null ? 'on a signal' : 'exit 0'}) without an explanation.`,
    )
    await ui.unmount()
  })
}

test('a failed result keeps the preview and puts the diagnostic under it', async ($, on) => {
  const clock = mock.clock(on)
  engine(on, () => ({
    chunks: [
      stdout(start('digest') + field('gist', DIGEST.gist)),
      stderr('pl: the reply was cut off before its end (8).\n'),
      stdout(result('digest', null, { code: 'truncated', message: 'cut off' })),
    ],
    code: 8,
  }))
  await $.turn.complete(turn())
  await clock.settle()

  const ui = await $.ui.mount({ ...PANE, surface: 'terminal' })
  expect(await markdown(ui)).toBe('修复只在一边跳过检查。')
  expect((await ui.find({ type: 'Text', text: /^pl: / }))?.text).toBe(
    'pl: the reply was cut off before its end (8).',
  )
  await ui.unmount()
})

test('an empty digest says there is nothing to explain', async ($, on) => {
  const clock = mock.clock(on)
  engine(on, () => ({
    chunks: digestStream({ gist: '', asks: [], terms: [] }).map(stdout),
    code: 0,
  }))
  await $.turn.complete(turn())
  await clock.settle()

  const ui = await $.ui.mount({ ...PANE, surface: 'terminal' })
  expect((await ui.find({ type: 'Text', text: /Nothing/ }))?.text).toBe(
    'Nothing to explain in this reply.',
  )
  expect(await ui.find({ type: 'Markdown' })).toBeUndefined()
  expect(await ui.find({ type: 'Text', text: /without/ })).toBeUndefined()
  await ui.unmount()
})

test('subagent, interrupted, refused, failed and empty turns start nothing', async ($, on) => {
  const clock = mock.clock(on)
  const spawned = engine(on, () => ({ chunks: digestStream().map(stdout), code: 0 }))
  await $.turn.complete(turn({ agentId: 'a-1' }))
  await $.turn.complete(turn({ reason: 'aborted', isAborted: true }))
  await $.turn.complete(turn({ reason: 'refusal', refusal: { category: null, explanation: null } }))
  await $.turn.complete(turn({ reason: 'error' }))
  await $.turn.complete(turn({ answer: '  \n' }))
  await clock.settle()

  expect([...spawned]).toEqual([])
})

for (const pane of ['closed', 'waiting', 'behind another tab'] as const) {
  test(`a pane that is ${pane} pauses the explanations`, async ($, on) => {
    const clock = mock.clock(on)
    const spawned = engine(on, () => ({ chunks: digestStream().map(stdout), code: 0 }), pane)
    await $.turn.complete(turn())
    await clock.settle()

    expect([...spawned]).toEqual([])
  })
}

test('a new turn kills the running request and its events never reach the pane', async ($, on) => {
  const clock = mock.clock(on)
  let firstClosed = false
  const spawned: string[] = []
  // The first preview's read of the pane state waits until `release`: the old request is then
  // in the middle of one piece, with the rest of its lines still to read, when the new one starts.
  let holdNextRead = false
  let release = () => {}
  const released = new Promise<void>(resolve => (release = resolve))
  let reportHeld = () => {}
  const held = new Promise<void>(resolve => (reportHeld = resolve))
  on('state.get', async (_, e, next) => {
    if (holdNextRead) {
      holdNextRead = false
      reportHeld()
      await released
    }
    return next(e)
  })
  on('ui.panes', () => ({
    value: [{ id: 'parlance', title: 'Parlance', isShown: true, isFocused: false, isPlaced: true }],
  }))
  on('session.id', () => ({ value: 's-1' }))
  on('turn.complete', (_, e) => ({ text: e.answer }))
  on('process.spawn', async function* (_, e, next) {
    const answer = e.argv[e.argv.length - 1] ?? ''
    spawned.push(answer)
    if (answer === 'first') {
      const killed = new Promise<void>(resolve =>
        next.signal.addEventListener('abort', () => resolve(), { once: true }),
      )
      holdNextRead = true
      // The engine ends this generator when the mod stops the child (`finally` runs).
      try {
        yield stdout(
        start('digest') +
          field('gist', 'OLD GIST') +
          item('asks', 0, 'OLD ASK') +
          item('terms', 0, { word: 'OLD TERM', ipa: null, meaning: 'm', here: 'h' }) +
          result('digest', { glossary: [], gist: 'OLD RESULT', asks: [], terms: [] }),
        )
        await killed
        return { value: { code: null, signal: 'SIGTERM' } }
      } finally {
        firstClosed = true
      }
    }
    for (const line of digestStream()) yield stdout(line)
    return { value: { code: 0, signal: null } }
  })

  await $.turn.complete(turn({ answer: 'first', turnId: 't-1' }))
  await held
  await $.turn.complete(turn({ answer: 'second', turnId: 't-2' }))
  await clock.settle()
  expect(spawned).toEqual(['first', 'second'])
  const ui = await $.ui.mount({ ...PANE, surface: 'terminal' })
  expect(await markdown(ui)).toContain('修复只在一边跳过检查。')

  // The old request now reads the rest of its piece and ends.
  release()
  await clock.settle()
  const text = await markdown(ui)
  expect(text).toContain('修复只在一边跳过检查。')
  expect(text).not.toContain('OLD')
  expect((await ui.find({ type: 'Text', text: 'Latest reply' }))?.text).toBe('Latest reply')
  expect(firstClosed).toBe(true)
  await ui.unmount()
})

test('a failed run shows the last pl diagnostic, cleaned for the pane', async ($, on) => {
  const clock = mock.clock(on)
  engine(on, () => ({
    chunks: [
      stderr('pl: using Claude Code session s-1…\npl: Keychain skipped in non-interactive mode.\n'),
      stderr('pl: an API key is required. \u001b[31mSet\u001b[0m DEEPSEEK_API_KEY\u0007.\n'),
    ],
    code: 3,
  }))
  await $.turn.complete(turn())
  await clock.settle()

  const ui = await $.ui.mount({ ...PANE, surface: 'desktop' })
  expect((await ui.find({ type: 'Text', text: /^pl: / }))?.text).toBe(
    'pl: an API key is required. Set DEEPSEEK_API_KEY.',
  )
  expect(await ui.find({ type: 'Markdown' })).toBeUndefined()
  await ui.unmount()
})

test('a session pl cannot read yet shows its exit 66 line', async ($, on) => {
  const clock = mock.clock(on)
  engine(on, () => ({
    chunks: [stderr('pl: no Claude Code session found for this directory.\n')],
    code: 66,
  }))
  await $.turn.complete(turn())
  await clock.settle()

  const ui = await $.ui.mount({ ...PANE, surface: 'terminal' })
  expect((await ui.find({ type: 'Text', text: /^pl: / }))?.text).toBe(
    'pl: no Claude Code session found for this directory.',
  )
  await ui.unmount()
})

test('notices are not shown as the reason a run failed', async ($, on) => {
  const clock = mock.clock(on)
  engine(on, () => ({
    chunks: [
      stderr('pl: using Claude Code session s-1… (started 14:02, prompts: 3)\n'),
      stderr('pl: Keychain skipped in non-interactive mode.\n'),
      stderr('pl: model gemma4:12b has no profile in preset compatible; the first token may be slow.\n'),
      stderr('pl: a PEM block was redacted from the text sent; a stray marker takes the text around it too.\n'),
      stderr('pl: the translation repeated the input unchanged; retrying without the conversation.\n'),
      stdout(start('digest')),
      stdout(result('digest', null, { code: 'aborted', message: 'The request was cancelled.' })),
    ],
    code: 130,
  }))
  await $.turn.complete(turn())
  await clock.settle()

  const ui = await $.ui.mount({ ...PANE, surface: 'terminal' })
  expect(await ui.find({ type: 'Text', text: /^pl: / })).toBeUndefined()
  expect((await ui.find({ type: 'Text', text: /without an explanation/ }))?.text).toBe(
    'pl ended (exit 130) without an explanation.',
  )
  await ui.unmount()
})

test('a lookup with nothing to show is a failure, not an install hint', async ($, on) => {
  const clock = mock.clock(on)
  engine(on, () => ({
    chunks: [
      stderr('pl: using Claude Code session s-1…\n'),
      stdout(start('quick')),
      stdout(result('quick', { glossary: [], translation: '', plain: '', command: null, terms: [], vocab: null, domain: null })),
    ],
    code: 0,
  }))
  await $.command.run(typed('one-sided skip'))
  await clock.settle()

  const ui = await $.ui.mount({ ...PANE, surface: 'terminal' })
  expect((await ui.find({ type: 'Text', text: /without an explanation/ }))?.text).toBe(
    'pl ended (exit 0) without an explanation.',
  )
  await ui.unmount()
})

test('pl missing from PATH asks to install it', async ($, on) => {
  const clock = mock.clock(on)
  engine(on, () => 'cannot start')
  await $.turn.complete(turn())
  await clock.settle()

  const ui = await $.ui.mount({ ...PANE, surface: 'terminal' })
  const text = (await ui.find({ type: 'Text', text: /Could not start/ }))?.text ?? ''
  expect(text).toContain('spawn pl ENOENT')
  expect(text).toContain('brew install zjlgdx/tap/parlance')
  await ui.unmount()
})

test("macOS's own /usr/bin/pl asks to install Parlance's", async ($, on) => {
  const clock = mock.clock(on)
  engine(on, () => ({
    chunks: [stdout('pl {-input <file>} {-output <file>}\n\tReads ASCII PL from stdin\n')],
    code: 255,
  }))
  await $.turn.complete(turn())
  await clock.settle()

  const ui = await $.ui.mount({ ...PANE, surface: 'terminal' })
  const text = (await ui.find({ type: 'Text', text: /without a Parlance result/ }))?.text ?? ''
  expect(text).toContain('exit 255')
  expect(text).toContain('brew install zjlgdx/tap/parlance')
  await ui.unmount()
})

test('/parlance answers {} and looks the phrase up in the pane', async ($, on) => {
  const clock = mock.clock(on)
  const spawned = engine(on, () => ({ chunks: quickStream().map(stdout), code: 0 }))
  const ran = await $.command.run(typed('  one-sided skip '))
  await clock.settle()

  expect(ran.text).toBeUndefined()
  expect(ran.context).toBeUndefined()
  expect(spawned.opened).toEqual(['parlance'])
  expect([...spawned]).toEqual([{ argv: QUERY_ARGV('one-sided skip') }])
  const ui = await $.ui.mount({ ...PANE, surface: 'terminal' })
  expect((await ui.find({ type: 'Text', text: /one-sided/ }))?.text).toBe('“one-sided skip”')
  const text = await markdown(ui)
  expect(text).toContain('修复用了单侧跳过。')
  expect(text).toContain('**Plain:** 只在一边跳过检查。')
  expect(text).toContain('- **one-sided skip**: 单侧跳过\n  这里指只跳过左边')
  expect(text).toContain('- **fix** /fɪks/: 修复')
  await ui.unmount()
})

test('a reply that was still checking the pane does not replace a newer lookup', async ($, on) => {
  const clock = mock.clock(on)
  let answerPanes = () => {}
  const panesAnswered = new Promise<void>(resolve => (answerPanes = resolve))
  const spawned = engine(on, () => ({ chunks: quickStream().map(stdout), code: 0 }), 'shown', panesAnswered)
  const reply = $.turn.complete(turn())
  await clock.settle()
  await $.command.run(typed('one-sided skip'))
  await clock.settle()
  answerPanes()
  await reply
  await clock.settle()

  expect(spawned.map(run => run.argv[run.argv.length - 1])).toEqual(['one-sided skip'])
  const ui = await $.ui.mount({ ...PANE, surface: 'terminal' })
  expect((await ui.find({ type: 'Text', text: /one-sided/ }))?.text).toBe('“one-sided skip”')
  await ui.unmount()
})

test('/parlance with no phrase only opens the pane', async ($, on) => {
  const clock = mock.clock(on)
  const spawned = engine(on, () => ({ chunks: quickStream().map(stdout), code: 0 }))
  const ran = await $.command.run(typed(''))
  await clock.settle()

  expect(ran.text).toBeUndefined()
  expect(spawned.opened).toEqual(['parlance'])
  expect([...spawned]).toEqual([])
})

test('/parlance --full explains the remembered reply with the lookup call', async ($, on) => {
  const clock = mock.clock(on)
  const spawned = engine(on, argv =>
    has(argv, '--digest')
      ? { chunks: digestStream().map(stdout), code: 0 }
      : { chunks: quickStream().map(stdout), code: 0 },
  )
  await $.turn.complete(turn())
  await clock.settle()
  const ran = await $.command.run(typed(' --full '))
  await clock.settle()

  expect(ran.text).toBeUndefined()
  expect([...spawned]).toEqual([{ argv: DIGEST_ARGV(ANSWER) }, { argv: QUERY_ARGV(ANSWER) }])
  const ui = await $.ui.mount({ ...PANE, surface: 'terminal' })
  expect((await ui.find({ type: 'Text', text: /Latest reply/ }))?.text).toBe('Latest reply, in full')
  expect(await markdown(ui)).toContain('**Plain:** 只在一边跳过检查。')
  await ui.unmount()
})

test('/parlance --full explains a reply that arrived while the pane was hidden', async ($, on) => {
  const clock = mock.clock(on)
  let pane: 'shown' | 'behind another tab' = 'shown'
  const spawned = engine(
    on,
    argv =>
      has(argv, '--digest')
        ? { chunks: digestStream().map(stdout), code: 0 }
        : { chunks: quickStream().map(stdout), code: 0 },
    () => pane,
  )
  await $.turn.complete(turn())
  await clock.settle()
  pane = 'behind another tab'
  await $.turn.complete(turn({ answer: 'A later reply.', turnId: 't-2' }))
  await clock.settle()
  await $.command.run(typed('--full'))
  await clock.settle()

  // The hidden pane started nothing for the later reply; --full explains it, not the first.
  expect([...spawned]).toEqual([{ argv: DIGEST_ARGV(ANSWER) }, { argv: QUERY_ARGV('A later reply.') }])
})

test('/parlance --full during a reply that is still completing explains that reply', async ($, on) => {
  const clock = mock.clock(on)
  let answerTurn = () => {}
  const turnAnswered = new Promise<void>(resolve => (answerTurn = resolve))
  const spawned = engine(
    on,
    () => ({ chunks: quickStream().map(stdout), code: 0 }),
    'behind another tab',
    Promise.resolve(),
    turnAnswered,
  )
  const reply = $.turn.complete(turn({ answer: 'The reply still completing.' }))
  await clock.settle()
  await $.command.run(typed('--full'))
  await clock.settle()
  answerTurn()
  await reply
  await clock.settle()

  expect([...spawned]).toEqual([{ argv: QUERY_ARGV('The reply still completing.') }])
})

test('/parlance --full with no remembered reply explains the latest one in the record', async ($, on) => {
  const clock = mock.clock(on)
  const spawned = engine(on, () => ({ chunks: quickStream().map(stdout), code: 0 }))
  await $.command.run(typed('--full'))
  await clock.settle()

  expect([...spawned]).toEqual([{ argv: QUERY_ARGV() }])
})

test('the command hint and the idle pane mention --full', async ($, on) => {
  const registered: { argumentHint?: string }[] = []
  on('command.register', (_, e) => {
    registered.push(e)
    return { value: { command: e.name } }
  })
  on('ui.open', () => ({ value: { isPlaced: true } }))
  on('session.start', (_, e) => ({ cwd: e.cwd }))
  await $.session.start({ cwd: '/', surface: 'terminal', isInteractive: true })

  expect(registered.map(command => command.argumentHint)).toEqual(['[phrase | --full]'])
  const ui = await $.ui.mount({ ...PANE, surface: 'terminal' })
  expect((await ui.find({ type: 'Text', text: /--full/ }))?.text).toContain('/parlance --full')
  await ui.unmount()
})

// An older pl rejects the options in ArgumentParser's words, before it writes any `pl:` line.
const unknown = (option: string): Run => ({
  chunks: [stderr(`Error: Unknown option '${option}'\nUsage: pl explain [<options>] [<text> ...]\n`)],
  code: 64,
})

test('a pl without --session asks to upgrade it, after the one rerun', async ($, on) => {
  const clock = mock.clock(on)
  const spawned = engine(on, argv =>
    has(argv, '--digest') ? unknown('--digest') : unknown('--session'),
  )
  await $.turn.complete(turn())
  await clock.settle()

  expect([...spawned]).toEqual([{ argv: DIGEST_ARGV(ANSWER) }, { argv: OLD_ARGV(ANSWER) }])
  const ui = await $.ui.mount({ ...PANE, surface: 'terminal' })
  expect((await ui.find({ type: 'Text', text: /too old/ }))?.text).toContain('brew upgrade parlance')
  await ui.unmount()
})

for (const option of ['--stream-json', '--digest'] as const) {
  test(`a pl without ${option} is rerun once the old way, and later requests start that way`, async ($, on) => {
    const clock = mock.clock(on)
    const spawned = engine(on, argv =>
      has(argv, '--stream-json') ? unknown(option) : { chunks: [stdout(RESULT + '\n')], code: 0 },
    )
    await $.turn.complete(turn())
    await clock.settle()

    expect([...spawned]).toEqual([{ argv: DIGEST_ARGV(ANSWER) }, { argv: OLD_ARGV(ANSWER) }])
    const ui = await $.ui.mount({ ...PANE, surface: 'terminal' })
    expect(await markdown(ui)).toContain('**Plain:** 只在一边跳过检查。')
    expect((await ui.find({ type: 'Text', text: /Upgrade pl/ }))?.text).toBe(LIVE)

    await $.command.run(typed('one-sided skip'))
    await clock.settle()
    await $.command.run(typed('--full'))
    await clock.settle()
    expect([...spawned].slice(2)).toEqual([{ argv: OLD_ARGV('one-sided skip') }, { argv: OLD_ARGV(ANSWER) }])
    expect((await ui.find({ type: 'Text', text: /Upgrade pl/ }))?.text).toBe(LIVE)
    await ui.unmount()
  })
}


test('a request that finds an old pl reruns the old way after a stale request found it first', async ($, on) => {
  const clock = mock.clock(on)
  const spawned: (readonly string[])[] = []
  let endSecond = () => {}
  const secondEnds = new Promise<void>(resolve => (endSecond = resolve))
  let reportSecond = () => {}
  const secondSpawned = new Promise<void>(resolve => (reportSecond = resolve))
  // The first request's last read of the pane state waits until `release`: it stands for any
  // delay between its pl exiting 64 and the request acting on that exit.
  let holdNextRead = false
  let release = () => {}
  const released = new Promise<void>(resolve => (release = resolve))
  let reportHeld = () => {}
  const held = new Promise<void>(resolve => (reportHeld = resolve))
  on('state.get', async (_, e, next) => {
    if (holdNextRead) {
      holdNextRead = false
      reportHeld()
      await released
    }
    return next(e)
  })
  on('ui.panes', () => ({
    value: [{ id: 'parlance', title: 'Parlance', isShown: true, isFocused: false, isPlaced: true }],
  }))
  on('session.id', () => ({ value: 's-1' }))
  on('turn.complete', (_, e) => ({ text: e.answer }))
  on('process.spawn', async function* (_, e) {
    spawned.push(e.argv)
    const text = e.argv[e.argv.length - 1] ?? ''
    if (!has(e.argv, '--stream-json')) {
      yield stdout(RESULT + '\n')
      return { value: { code: 0, signal: null } }
    }
    yield stderr("Error: Unknown option '--digest'\n")
    if (text === 'first') {
      // A line without its newline is drawn at the end, after the exit: that read is held.
      yield stdout(event({ type: 'reset', reason: 'copy_retry' }).trimEnd())
      holdNextRead = true
      return { value: { code: 64, signal: null } }
    }
    reportSecond()
    await secondEnds
    return { value: { code: 64, signal: null } }
  })

  await $.turn.complete(turn({ answer: 'first', turnId: 't-1' }))
  await held
  // The second request starts the new way while the first has not yet acted on its exit 64.
  await $.turn.complete(turn({ answer: 'second', turnId: 't-2' }))
  await secondSpawned
  release()
  await clock.settle()
  endSecond()
  await clock.settle()

  expect(spawned).toEqual([DIGEST_ARGV('first'), DIGEST_ARGV('second'), OLD_ARGV('second')])
  const ui = await $.ui.mount({ ...PANE, surface: 'terminal' })
  expect(await markdown(ui)).toContain('**Plain:** 只在一边跳过检查。')
  expect((await ui.find({ type: 'Text', text: /Upgrade pl/ }))?.text).toBe(LIVE)
  await ui.unmount()
})

// TEXT that spells an option is still TEXT: the old way's output is one JSON object.
for (const how of ['a reply', 'a lookup'] as const) {
  test(`${how} that reads --stream-json is explained the old way on an old pl`, async ($, on) => {
    const clock = mock.clock(on)
    const spawned = engine(on, argv =>
      has(argv, '--stream-json') ? unknown('--stream-json') : { chunks: [stdout(RESULT + '\n')], code: 0 },
    )
    if (how === 'a lookup') {
      await $.turn.complete(turn())
      await clock.settle()
      await $.command.run(typed('--stream-json'))
    } else {
      await $.turn.complete(turn({ answer: '--stream-json' }))
    }
    await clock.settle()

    expect([...spawned].at(-1)).toEqual({ argv: OLD_ARGV('--stream-json') })
    const ui = await $.ui.mount({ ...PANE, surface: 'terminal' })
    expect(await markdown(ui)).toContain('**Plain:** 只在一边跳过检查。')
    expect(await ui.find({ type: 'Text', text: /without/ })).toBeUndefined()
    await ui.unmount()
  })
}
