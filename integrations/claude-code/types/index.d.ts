// What the pane draws. The tag in register.tsx (`shape`) changes whenever this does.
export type ParlanceView =
  | { kind: 'idle' }
  // `markdown`: the preview of the parts that have arrived; never a result.
  | { kind: 'running'; subject: string; markdown?: string }
  | { kind: 'done'; subject: string; markdown: string; digest: boolean }
  // `subject` and `markdown`: the preview that had arrived when the run failed.
  | { kind: 'failed'; message: string; subject?: string; markdown?: string }

declare module 'claude-code' {
  interface PluginState {
    parlance: { view: Shaped<ParlanceView> }
  }
}
