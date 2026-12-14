import type { MotionID } from './CodexMotion.vue'
import type { Activity, Live } from './session'

export type Progress = { label: string; motion: MotionID }

const dwell = 2000
const finished = (step: Activity) => ['completed', 'failed', 'cancelled'].includes(step.status)
const verbs: Record<string, string> = {
  execute: '正在运行',
  read: '正在读取',
  edit: '正在编辑',
  fetch: '正在获取',
}
const results: Record<string, string> = {
  failed: '失败',
  paused: '已暂停',
  pending: '等待',
  cancelled: '已取消',
}

// Keep arguments and full paths in the disclosure.
function action(step: Activity): Progress {
  const { kind, status } = step
  const line = step.title.trim().split(/\r?\n/, 1)[0]
  const running = status === 'in_progress'
  const verb = running
    ? (verbs[kind ?? ''] ?? '正在执行')
    : (results[status] ?? (kind === 'execute' ? '已运行' : '已完成'))
  if (kind === 'read' || kind === 'edit') {
    const file = line
      .replace(/^(Read|Edit|Reading|Editing)\s+/i, '')
      .split(/[\\/]/)
      .at(-1)
    return { label: verb + ' ' + (file || '文件'), motion: kind === 'read' ? 'reading' : 'editing' }
  }
  if (kind === 'search')
    return {
      label: running ? '正在搜索…' : verb + '搜索',
      motion: /^Open page(: |$)/.test(line) ? 'fetch' : 'search',
    }
  if (kind === 'fetch') return { label: verb + '网页内容', motion: 'fetch' }
  if (kind === 'execute') {
    const [path, arg] = line.split(/\s+/, 2)
    const command =
      path
        .split(/[\\/]/)
        .at(-1)
        ?.replace(/\.exe$/i, '') ?? ''
    if (running && (command === 'rg' || command === 'grep')) return { label: '正在搜索…', motion: 'search' }
    if (running && command === 'cat' && arg && !arg.startsWith('-')) {
      const file = arg
        .replace(/^['"]+|['";]+$/g, '')
        .split(/[\\/]/)
        .at(-1)
      if (file) return { label: '正在读取 ' + file, motion: 'reading' }
    }
    if (command === 'git' && /^[a-z][a-z-]*$/i.test(arg || ''))
      return { label: verb + ' git ' + arg, motion: 'tools' }
    if (/^(cd|sh|zsh|bash|cmd|powershell|pwsh|env)$/i.test(command) || !/^[\w.-]+$/.test(command))
      return { label: verb + '命令', motion: 'tools' }
    return { label: verb + ' ' + command, motion: 'tools' }
  }
  const brief = line.length > 32 ? line.slice(0, 32) + '…' : line
  return { label: verb + (brief ? ' ' + brief : '操作'), motion: kind === 'think' ? 'thinking' : 'tools' }
}

function headline(live: Live, streaming: boolean): Progress {
  if (live.compaction === 'in_progress') return { label: '正在压缩上下文…', motion: 'compact' }
  const steps = live.activity?.filter((step) => !step.beforeMessageId) ?? []
  const active = steps.filter((step) => step.status === 'in_progress')
  if (active.length > 1) return { label: '正在执行 ' + active.length + ' 项操作', motion: 'parallel' }
  if (active.length) return action(active[0])
  const waiting = steps.findLast((step) => step.status === 'paused' || step.status === 'pending')
  if (waiting)
    return { label: action(waiting).label, motion: waiting.status === 'paused' ? 'paused' : 'pending' }
  if (live.phase === 'thinking') return { label: '正在思考…', motion: 'thinking' }
  if (live.phase === 'answering' && streaming) return { label: '正在回复…', motion: 'reply' }
  return { label: '正在处理…', motion: 'working' }
}

// The view schedules a single wake-up. Receiving text extends the reply window
// without restarting a timer for each token.
export class CodexProgressTiming {
  shown?: Progress
  deadline?: number
  private live?: Live
  private holdUntil = 0
  private replyUntil = 0
  private toolReady?: number
  private recent?: Activity

  receive(event: Live | undefined, now: number) {
    const previous = this.live
    const turn = event?.turnId ?? event?.activeTurn
    const oldTurn = previous?.turnId ?? previous?.activeTurn
    const newTurn = !previous || (turn != null && oldTurn != null && turn !== oldTurn)
    this.live = event?.phase === 'idle' ? undefined : event
    if (!this.live || newTurn) {
      this.shown = undefined
      this.deadline = undefined
      this.toolReady = undefined
      this.recent = undefined
      this.holdUntil = 0
      this.replyUntil = 0
    }
    if (!this.live) return
    const { phase, messageId, text, activity = [] } = this.live
    if (phase !== 'answering') this.replyUntil = 0
    else if (previous && text && (messageId !== previous.messageId || text !== previous.text))
      this.replyUntil = now + dwell
    if (!newTurn && this.live.activity !== previous.activity) {
      const seen = new Set(previous.activity?.filter(finished).map((step) => step.id))
      const last = activity.findLast((step) => finished(step) && !seen.has(step.id))
      if (last) this.recent = last
    }
    if (activity.some((step) => step.status === 'in_progress')) this.toolReady ??= newTurn ? now : now + 200
    else this.toolReady = undefined
    this.advance(now)
  }

  advance(now: number) {
    if (!this.live) return
    let next = headline(this.live, now < this.replyUntil)
    if (['pending', 'paused', 'compact'].includes(next.motion)) {
      this.shown = next
      this.holdUntil = 0
      this.recent = undefined
      this.deadline = undefined
      return
    }
    const ready = Math.max(this.holdUntil, this.toolReady ?? 0)
    if (now < ready) {
      this.deadline = ready
      return
    }
    const completion = this.toolReady == null ? this.recent : undefined
    if (completion) next = { label: action(completion).label, motion: 'working' }
    this.recent = undefined
    if (completion || next.label !== this.shown?.label) this.holdUntil = now + dwell
    this.shown = next
    if (now < this.holdUntil) this.deadline = this.holdUntil
    else if (now >= this.replyUntil) this.deadline = undefined
    else if ((this.deadline ?? 0) <= now) this.deadline = this.replyUntil
  }
}
