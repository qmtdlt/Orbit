import type { LocalSend, QueueItem, Settings } from './drafts'
import type { Message, SessionOption } from './session'

// The request ID exists before upload. Core assigns the transcript ID later.
export interface Outgoing {
  requestId: string
  text: string
  after?: string
  historyAnchor?: string
  local?: LocalSend
  queue?: QueueItem
  uploads?: File[]
  messageId?: string
  confirmed?: boolean
  waiting?: boolean
}

export interface OutboxState {
  receipts?: Record<string, string>
  delivering?: string
  deliveringMessageId?: string
  outbox?: QueueItem[]
}

export const promptSettingOrder = ['model', 'reasoning_effort', 'fast-mode', 'mode']

// Use the values visible on this exact send when a queued predecessor could
// change them. Keep plain steering and ordinary queue entries eligible for
// sendNow by avoiding redundant snapshots.
export function promptSettings(
  mode: string,
  selected: Settings,
  options: SessionOption[] | undefined,
  earlierSettings: boolean,
  fallback?: Settings,
) {
  const values = { ...fallback }
  if (mode === 'queue' && (earlierSettings || Object.keys(selected).length)) {
    for (const option of options ?? []) {
      if (
        promptSettingOrder.includes(option.configId) &&
        option.currentValue &&
        option.options?.some((choice) => choice.value === option.currentValue)
      )
        values[option.configId] = option.currentValue
    }
  }
  return { ...values, ...selected }
}

export function resolveEdit(state: OutboxState, id: string, changed: boolean | undefined) {
  if (!state.outbox?.some((m) => m.id === id) && !state.receipts?.[id]) return 'removed'
  // No flag on legacy pending edits means there is no reliable baseline.
  return changed === false ? 'discard-copy' : 'keep-edits'
}

export function emptyFirstSession(
  state: OutboxState & { state: string; outboxVersion?: string },
  outgoing: Outgoing[],
  editingId: string | undefined,
  history: Message[],
) {
  return (
    state.state === 'available' &&
    !!state.outboxVersion &&
    !state.outbox?.length &&
    !Object.keys(state.receipts || {}).length &&
    !outgoing.length &&
    !editingId &&
    !history.length
  )
}

function queueImages(item: QueueItem) {
  return item.images ?? (item.image ? [item.image] : [])
}

// Some adapters write history before reporting a receipt. Match only new rows,
// once each, never a previous identical prompt or a message still waiting its turn.
export function matchEchoes(items: Outgoing[], added: Message[], writer: OutboxState) {
  const used = new Set(Object.values(writer.receipts ?? {}))
  for (const item of items) if (item.messageId) used.add(item.messageId)
  for (const row of added) {
    if (row.role !== 'user' || used.has(row.id)) continue
    const item = items.find((m) => {
      if (m.messageId || m.text !== row.text || (m.local?.failure && !m.local.uncertain)) return false
      if (writer.receipts && m.requestId !== writer.delivering && !m.queue?.attempting && !m.queue?.failed)
        return false
      const images = m.queue ? queueImages(m.queue) : []
      const files = (m.queue?.files ?? m.local?.files ?? []).map((f) => f.name)
      return (
        images.length === (row.images?.length ?? 0) &&
        images.every((v, i) => v === row.images?.[i]) &&
        files.length === (row.files?.length ?? 0) &&
        files.every((v, i) => v === row.files?.[i])
      )
    })
    if (item) item.messageId = row.id
  }
}

// Only decorate a copy. The encrypted history cache must contain server rows alone.
export function overlayOutgoing(rows: Message[], items: Outgoing[], writer: OutboxState) {
  if (!items.length) return rows
  const aliases = new Map<string, string>()
  for (const item of items) {
    if (item.waiting) continue
    const key = 'outgoing/' + item.requestId
    const queue = item.queue
    const index = item.messageId ? rows.findIndex((m) => m.role === 'user' && m.id === item.messageId) : -1
    const controls =
      queue &&
      !item.confirmed &&
      writer.delivering !== item.requestId &&
      !queue.attempting &&
      (queue.failed || item.waiting)
        ? queue
        : undefined
    if (index >= 0) {
      aliases.set(key, rows[index].id)
      if (controls?.failed || item.local?.failure)
        rows[index] = { ...rows[index], queue: controls, local: item.local }
      continue
    }
    const row: Message = {
      role: 'user',
      id: key,
      text: item.text,
      local: item.local,
      queue: controls,
      images: queue && queueImages(queue),
      files: queue?.files?.map((file) => file.name),
      uploads: item.uploads,
    }
    const after = item.after && (aliases.get(item.after) || item.after)
    let anchor = after ? rows.findIndex((m) => m.id === after) : -1
    if (anchor < 0 && item.historyAnchor) anchor = rows.findIndex((m) => m.id === item.historyAnchor)
    if (item.waiting || (anchor < 0 && item.after)) rows.push(row)
    else rows.splice(anchor + 1, 0, row)
  }
  return rows
}
