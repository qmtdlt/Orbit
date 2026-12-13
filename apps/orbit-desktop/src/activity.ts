import { api, indicators, conversations, tabs, type Tab } from './workspace'
import { completed } from './preferences'
interface Row {
  role: string
  text: string
  id: string
}
interface Update {
  cursor: string
  changes: Row[]
  writer: { state: string; lease?: string; outbox?: { failed?: boolean }[] }
}
interface Live {
  phase: string
  activeTurn?: number
  messageId?: string
  outcome?: string
  text?: string
}
const cursors = new Map<string, { cursor: string; answer?: string }>()
const polling = new Set<string>()
function closed(t: Tab) {
  return !t.host.revoked && indicators[t.key] === 'busy' && !tabs.value.some((open) => open.key === t.key)
}
async function check(t: Tab) {
  if (polling.has(t.key) || !closed(t)) return
  polling.add(t.key)
  try {
    const path = 'sessions/' + t.session.id + '/'
    const last = cursors.get(t.key)
    const batch = await api<Update>(t.host, path + 'updates', { cursor: last?.cursor || '' })
    if (!closed(t)) return
    const w = batch.writer,
      row = batch.changes?.at(-1)
    const answer = row ? (row.role === 'assistant' ? row.text : '') : last?.answer
    cursors.set(t.key, { cursor: batch.cursor, answer })
    if (w.state === 'busy' && !w.outbox?.[0]?.failed) return
    let success = !!answer,
      reply = answer
    if (w.lease) {
      const live = await api<Live>(t.host, path + 'live', { lease: w.lease, after: 0 })
      if (!closed(t) || live.activeTurn || live.phase !== 'idle') return
      success =
        live.outcome !== 'stopped' &&
        live.outcome !== 'failed' &&
        !!(live.messageId || live.outcome === 'completed' || answer)
      reply = live.text || answer
    }
    if (success && !w.outbox?.[0]?.failed) completed(t, reply || '')
    else delete indicators[t.key]
  } catch {
    /* Keep the last cursor until the computer is reachable. */
  } finally {
    polling.delete(t.key)
  }
}
export function followClosed() {
  for (const key of cursors.keys())
    if (indicators[key] !== 'busy' || tabs.value.some((t) => t.key === key)) cursors.delete(key)
  for (const t of conversations.value) if (closed(t)) void check(t)
}
