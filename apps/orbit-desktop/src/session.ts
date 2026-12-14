import { computed, reactive, ref, watch, onBeforeUnmount } from 'vue'
import {
  emptyFirstSession,
  matchEchoes,
  overlayOutgoing,
  promptSettingOrder,
  promptSettings,
  resolveEdit,
  type OutboxState,
  type Outgoing,
} from './outgoing'
import {
  base64,
  isImageUpload,
  requiresIdle,
  queueFiles,
  loadDraft,
  saveDraft,
  unpackFile,
  type Settings,
  type QueueItem,
  type LocalSend,
} from './drafts'
import { beforeClose, load, save } from './store'
import { confirmAction } from './confirm'
import { parseCommand, type GoalAction } from './slashCommands'
import { completed, preferences } from './preferences'
import { approvalDefaults, creationDefaults, engineSelection, rememberApproval } from './sessionPreferences'
import {
  api,
  beforeQuarantine,
  closeChat,
  openChat,
  tabFor,
  tabs,
  unindexFirstDraft,
  type Session,
  CoreError,
  notify,
  type Tab,
  wait,
  agent,
  indicators,
  cacheLibrary,
  closingChat,
  releaseClosedChat,
} from './workspace'

export interface QueueEntry {
  id: string
  text: string
  mode: string
  failed?: boolean
  uncertain?: boolean
  failure?: string
  settingsFailed?: boolean
  sendNow?: boolean
  settings?: Settings
  imageSources: (string | File)[]
  fileNames: string[]
  delivering?: boolean
  uploading?: boolean
  editing?: boolean
  local?: boolean
  queue?: QueueItem
}

export interface Message {
  id: string
  role: string
  text: string
  append?: boolean
  images?: string[]
  files?: string[]
  local?: LocalSend
  uploads?: File[]
  queue?: QueueItem
}
interface Approval {
  id: string
  title: string
  detail?: string
  options: { optionId: string; name: string }[]
}
interface Writer extends OutboxState {
  state: string
  lease?: string
  outboxVersion?: string
  permissions?: Approval[]
  suggestion?: { replyId: string; text: string }
  serialDelivery?: boolean
}
interface Batch {
  cursor: string
  reset: boolean
  changes: Message[]
  writer: Writer
}
export interface SessionOption {
  configId: string
  currentValue: string
  options: { value: string; name: string; description?: string }[]
}
export interface Activity {
  id: string
  title: string
  status: string
  kind?: string
  beforeMessageId?: string
}
export interface Live {
  version: number
  activityVersion?: number
  thoughtVersion?: number
  planVersion?: number
  phase: string
  planMode?: boolean
  canSetGoal?: boolean
  commands?: string[]
  commandStatus?: { messageId: string; text: string }
  compaction?: 'in_progress' | 'completed' | 'failed' | 'cancelled'
  goal?: { objective: string; status: string; tokensUsed?: number; timeUsedSeconds?: number }
  goalActions?: GoalAction[]
  canListPlugins?: boolean
  plan?: { content: string; status: string }[]
  elapsedMs?: number
  outcome?: string
  turnId?: number
  activeTurn?: number
  messageId?: string
  text?: string
  epoch: number
  append?: boolean
  permissions?: Approval[]
  activity?: Activity[]
  thought?: string
  options?: SessionOption[]
}
function recentHistory(rows: Message[]) {
  const result: Message[] = []
  const encoder = new TextEncoder()
  let budget = 256 * 1024
  for (const item of rows.slice(-100).reverse()) {
    const bytes = encoder.encode(item.text)
    if (bytes.length > budget) {
      if (!result.length) result.push({ ...item, text: '…' + new TextDecoder().decode(bytes.slice(-budget)) })
      break
    }
    result.push(item)
    budget -= bytes.length
  }
  return result.reverse()
}
export function useSession(tab: Tab, visible: () => boolean) {
  const { host, session, project } = tab
  const path = computed(() => 'sessions/' + session.id + '/')
  const preparing = ref(!!tab.creation)
  const externalBusy = ref(false)
  const acquiring = ref(false)
  let pendingWrite: Promise<unknown> | undefined
  const configuring = ref(false)
  const restoringDefaults = computed(() => preparing.value && configuring.value)
  const writer = ref<Writer>({ state: 'loading' })
  const history = ref<Message[]>([])
  const live = ref<Live>()
  const error = ref(''),
    streamError = ref(''),
    working = ref(false)
  const draft = ref(''),
    files = ref<File[]>([])
  const hasDraft = computed(() => !!draft.value.trim() || files.value.length > 0)
  const sending = ref(false)
  const stoppingTurn = ref<number>()
  const outgoing = reactive<Outgoing[]>([])
  const queuePreviews = reactive(new Map<string, File[]>())
  const editingQueueId = ref<string>()
  const unconfirmed = computed(() => outgoing.flatMap((m) => (m.local ? [m.local] : [])))
  const draftLocked = computed(() => !loaded.value || (working.value && !sending.value))
  const reload = ref(0)
  const editingId = ref<string>()
  let editChanged = false
  // A message taken back for editing owns its snapshot. Changing its picker
  // must not reconfigure the writer or set the next new conversation's defaults.
  let messageOnly = false
  let clearingCommand = false
  let cursor = '',
    disposed = false
  let cacheTimer = 0
  // A new editor starts empty. A delayed cache read must never replace what was typed.
  const loaded = ref(!!tab.creation),
    nextSettings = ref<Settings>({}),
    cached = ref(false)
  const cacheName = computed(() => 'history/' + session.id)
  let draftTimer = 0
  function flushDraft() {
    if (draftTimer) void snapshot().catch(notify)
    if (cacheTimer) cacheHistory()
  }
  function close() {
    flushDraft()
    if (!writer.value.lease && !sending.value && !preparing.value && writer.value.state !== 'opening') return
    releaseClosedChat(host, session.id, async () => {
      // Finish a send already requested by the user, including the first automatic acquisition.
      await pendingWrite
      return writer.value.lease
    })
  }
  beforeClose.add(close)
  function saveOnExpiry(expired: Tab['host']) {
    if (expired === host) flushDraft()
  }
  beforeQuarantine.add(saveOnExpiry)
  function snapshot() {
    clearTimeout(draftTimer)
    draftTimer = 0
    if (!loaded.value || !session.id || host.revoked || host.draftPrefix !== tab.draftPrefix)
      return Promise.resolve()
    return saveDraft(
      tab,
      draft.value,
      files.value,
      nextSettings.value,
      unconfirmed.value,
      editingId.value,
      editChanged,
      messageOnly,
    )
  }
  watch(
    [draft, files, nextSettings],
    () => {
      if (!loaded.value || disposed) return
      if (!clearingCommand && messageOnly && !draft.value && !files.value.length) {
        messageOnly = false
        nextSettings.value = {}
      }
      if (editingId.value) editChanged = true
      if (!session.id) {
        if (tab.creation) tab.creation.hasDraft = !!draft.value || !!files.value.length
        return
      }
      clearTimeout(draftTimer)
      draftTimer = window.setTimeout(() => void snapshot().catch(notify), 320)
    },
    { deep: true, flush: 'sync' },
  )
  if (tab.creation) {
    watch(
      () => session.id,
      () => {
        if (tab.creation?.hasDraft) void snapshot().catch(notify)
      },
      { once: true, flush: 'sync' },
    )
  }
  async function restore() {
    try {
      await closingChat(tab.key)
      if (disposed || host.revoked) return
      const [item, rows] = await Promise.all([
        loadDraft(tab),
        load<Message[]>(host.id, cacheName.value).catch(notify),
      ])
      if (disposed || host.revoked) return
      if (rows?.length) {
        history.value = rows
        cached.value = true
      }
      if (item) {
        // Earlier versions stored an unconfirmed send in the draft itself.
        const stored = item.pending
          ? [{ ...item.pending, text: item.text, files: item.files, failure: undefined, uncertain: true }]
          : (item.outgoing ?? [])
        if (!item.pending) {
          draft.value = item.text
          files.value = item.files.map(unpackFile)
          nextSettings.value = item.settings || {}
          messageOnly = !!item.messageOnly || !!item.edit
        }
        for (const saved of stored) {
          const local = {
            ...saved,
            text: saved.text.trim(),
            files: saved.files.map(unpackFile),
            failure: saved.failure || '未收到电脑确认',
            uncertain: saved.uncertain ?? true,
          }
          outgoing.push({
            requestId: local.requestId,
            text: local.text,
            local,
            after: messages.value.at(-1)?.id,
            historyAnchor: history.value.at(-1)?.id,
            waiting: local.mode === 'queue',
          })
        }
        editingId.value = item.edit
        // Legacy pending edits have no reliable baseline. Keep them on conflict.
        editChanged = !!item.edit && item.editChanged !== false
        if (stored.some((m) => m.uncertain !== false)) indicators[tab.key] = 'pending'
      } else if (tab.firstId) {
        // A crash can leave an index reservation before the first manifest.
        await unindexFirstDraft(tab)
      }
      loaded.value = true
    } catch (e) {
      error.value = String(e)
    }
  }
  if (!tab.creation) void restore()
  function cacheHistory() {
    clearTimeout(cacheTimer)
    cacheTimer = 0
    if (!host.revoked && loaded.value && !cached.value)
      void save(host.id, cacheName.value, recentHistory(history.value)).catch(notify)
  }
  onBeforeUnmount(() => {
    disposed = true
    queuePreviews.clear()
    beforeClose.delete(close)
    beforeQuarantine.delete(saveOnExpiry)
    close()
  })
  const queueOnly = computed(
    () =>
      agent(tab.project) === 'Antigravity' ||
      writer.value.serialDelivery ||
      requiresIdle(draft.value) ||
      !!Object.keys(nextSettings.value).length,
  )
  const delivery = computed(() => (queueOnly.value ? 'queue' : preferences.delivery))
  const suggestion = computed(() => {
    const last = history.value.at(-1),
      s = writer.value.suggestion
    return !draft.value &&
      !files.value.length &&
      !outgoing.length &&
      !writer.value.outbox?.length &&
      !working.value &&
      writer.value.state === 'ready' &&
      live.value?.phase === 'idle' &&
      !error.value &&
      !streamError.value &&
      last?.role === 'assistant' &&
      s?.replyId === last.id
      ? s.text
      : ''
  })
  const reconnect = ref(0)
  let historyLimit = ''
  const paused = ref(false)
  const resuming = ref(false)
  const refresh = () => reload.value++
  function resync() {
    historyLimit = ''
    if (!loaded.value) void restore()
    refresh()
    reconnect.value++
  }
  const request = <T>(method: string, body: object) => {
    if (host.draftPrefix !== tab.draftPrefix)
      return Promise.reject<T>(new CoreError(403, '电脑授权已改变，请重新打开对话'))
    return api<T>(host, path.value + method, body)
  }
  const lease = computed(() => writer.value.lease)
  async function acquireWriter() {
    if (lease.value) return lease.value
    acquiring.value = true
    externalBusy.value = false
    try {
      writer.value = await request<Writer>('takeover', {})
      if (!writer.value.lease) throw Error('对话正在加载，请稍后重试')
      return writer.value.lease
    } finally {
      acquiring.value = false
    }
  }
  function handleConflict(e: unknown) {
    if (!(e instanceof CoreError) || e.status !== 409) return false
    if (e.code === 'thread_active_writer') externalBusy.value = true
    else if (e.code === 'session_occupied' || e.message.includes('另一台设备正在使用'))
      writer.value = { state: 'occupied' }
    else return false
    return true
  }
  function prepareTools() {
    if (
      resuming.value ||
      writer.value.state !== 'available' ||
      preparing.value ||
      working.value ||
      error.value
    )
      return
    // The first live snapshot finishes loading settings and enables the controls.
    preparing.value = true
    pendingWrite = acquireWriter().catch((e) => {
      preparing.value = false
      if (!handleConflict(e) && !disposed) notify(e)
    })
  }
  watch(lease, () => {
    stoppingTurn.value = undefined
  })
  const running = computed(
    () =>
      !!live.value &&
      !streamError.value &&
      !error.value &&
      live.value.phase !== 'idle' &&
      (!!live.value.activeTurn || ['thinking', 'answering', 'working'].includes(live.value.phase)),
  )
  const approvals = computed(() =>
    live.value && !streamError.value ? live.value.permissions || [] : writer.value.permissions || [],
  )
  const visibleQueue = computed<QueueEntry[]>(() => {
    const state = writer.value
    const inTranscript = new Set(outgoing.filter((o) => !o.waiting).map((o) => o.requestId))
    const seenUserIds = new Set(history.value.filter((m) => m.role === 'user').map((m) => m.id))
    const outboxIds = new Set<string>()
    const entries: QueueEntry[] = []
    for (const item of state.outbox ?? []) {
      outboxIds.add(item.id)
      if (inTranscript.has(item.id)) continue
      if (
        !item.failed &&
        item.id === state.delivering &&
        state.deliveringMessageId &&
        seenUserIds.has(state.deliveringMessageId)
      ) {
        continue
      }
      const cachedImages = queuePreviews.get(item.id)
      const serverImages = item.images ?? (item.image ? [item.image] : [])
      entries.push({
        id: item.id,
        text: item.text,
        mode: item.mode,
        failed: !!item.failed,
        settingsFailed: !!item.settingsFailed,
        sendNow: !!item.sendNow,
        settings: item.settings,
        imageSources: cachedImages?.length ? cachedImages : serverImages,
        fileNames: (item.files ?? []).map((f) => f.name),
        delivering: state.delivering === item.id || !!item.attempting,
        editing: editingQueueId.value === item.id,
        queue: item,
      })
    }
    for (const item of outgoing) {
      if (!item.waiting || outboxIds.has(item.requestId)) continue
      const localFiles = item.local?.files ?? item.uploads ?? []
      entries.push({
        id: item.requestId,
        text: item.text,
        mode: item.local?.mode ?? 'queue',
        failed: !!item.local?.failure,
        uncertain: !!item.local?.uncertain,
        failure: item.local?.failure,
        settings: item.local?.settings,
        imageSources: localFiles.filter(isImageUpload),
        fileNames: localFiles.filter((f) => !isImageUpload(f)).map((f) => f.name),
        uploading: !item.local?.failure,
        local: true,
      })
    }
    return entries
  })
  const messages = computed(() => {
    const rows = history.value.slice()
    const tip = live.value
    // /status has its own panel. Keep the live offset intact for later deltas.
    if (tip?.text && (!tip.commandStatus || tip.messageId !== tip.commandStatus.messageId)) {
      const index = tip.messageId ? rows.findIndex((m) => m.id === tip.messageId) : -1
      if (index >= 0) {
        if (tip.text.length > rows[index].text.length && tip.text.startsWith(rows[index].text)) {
          rows[index] = { ...rows[index], text: tip.text }
        }
      } else if (rows.at(-1)?.text !== tip.text && (running.value || tip.messageId)) {
        rows.push({ id: tip.messageId || 'live', text: tip.text, role: 'assistant' })
      }
    }
    return overlayOutgoing(rows, outgoing, writer.value)
  })
  function apply(batch: Batch) {
    const previous =
      outgoing.length && batch.changes?.length && writer.value.state !== 'loading'
        ? new Set(history.value.map((m) => m.id))
        : undefined
    if (cached.value && !cursor && !historyLimit) {
      history.value = []
      cached.value = false
    }
    if (batch.reset || batch.changes?.length) {
      const rows = batch.reset ? [] : history.value.slice()
      const positions = new Map(rows.map((m, i) => [m.id, i]))
      for (const m of batch.changes || []) {
        const i = positions.get(m.id)
        if (i === undefined) {
          positions.set(m.id, rows.length)
          rows.push(m)
        } else if (m.append) {
          const old = rows[i]
          rows[i] = {
            ...old,
            ...m,
            text: old.text + m.text,
            files: [...(old.files || []), ...(m.files || [])],
            images: [...new Set([...(old.images || []), ...(m.images || [])])],
          }
        } else rows[i] = m
      }
      history.value = rows
      if (!cacheTimer) cacheTimer = window.setTimeout(cacheHistory, 750)
    }
    cursor = batch.cursor
    writer.value = batch.writer
    if (tab.firstId && history.value.some((m) => m.role === 'user')) {
      tab.firstId = undefined
      void unindexFirstDraft(tab)?.catch(notify)
    }
    if (batch.writer.state !== 'available') externalBusy.value = false
    if (!batch.writer.lease && batch.writer.state !== 'opening') preparing.value = false
    reconcile(batch.writer, previous ? history.value.filter((m) => !previous.has(m.id)) : [])
    const edit = editingId.value
    if (edit && !working.value && (batch.writer.lease || batch.writer.outboxVersion)) {
      const result = resolveEdit(batch.writer, edit, editChanged)
      if (result !== 'removed') {
        if (result === 'discard-copy') {
          draft.value = ''
          files.value = []
          nextSettings.value = {}
        }
        notify('原消息仍在队列中或已经发送' + (result === 'keep-edits' ? '，已保留后续修改' : ''))
      }
      editingId.value = undefined
      editChanged = false
      void snapshot().catch(notify)
    }
    if (indicators[tab.key] === 'busy' && !batch.writer.lease && !batch.writer.outbox?.length) {
      const last = history.value.at(-1)
      if (!historyLimit && last?.role === 'assistant' && batch.writer.state === 'available')
        completed(tab, last.text)
      else delete indicators[tab.key]
    }
  }
  async function recoverFirstDraft(cancelled: () => boolean) {
    const active = () =>
      !cancelled() &&
      !disposed &&
      !host.revoked &&
      visible() &&
      host.draftPrefix === tab.draftPrefix &&
      !working.value
    if (!active() || !tab.firstId) return
    // A 404 alone does not establish that a prompt never ran. Consult the
    // saved queue without opening a writer and keep any uncertain sends tied
    // to their original request IDs.
    const state = await api<Writer>(host, path.value + 'writer')
    if (!active()) return
    writer.value = state
    reconcile(state, [])
    if (!hasDraft.value || !emptyFirstSession(state, outgoing, editingId.value, history.value)) return
    if (
      !(await confirmAction(
        '恢复首条草稿？',
        '原空会话已失效。把草稿和附件移到同一项目的新会话中，内容不会自动发送。',
        '恢复草稿',
      )) ||
      !active()
    )
      return
    working.value = true
    try {
      await snapshot()
      if (
        cancelled() ||
        disposed ||
        !hasDraft.value ||
        !tab.firstId ||
        host.draftPrefix !== tab.draftPrefix ||
        !visible()
      )
        return
      const initial = creationDefaults(host.id, agent(project), host.info)
      const row = await api<Session>(host, 'projects/' + project.id + '/sessions', {
        requestId: tab.firstId,
        ...initial.body,
      })
      if (!row.id || row.projectId !== project.id || row.id === session.id)
        throw Error('新会话无效，已保留草稿')
      const next = tabFor({ host, project }, row)
      if (next.firstId || (await loadDraft(next)) || tabs.value.some((t) => t.key === next.key))
        throw Error('新会话已有草稿，已保留原件')
      if (disposed || cancelled() || host.revoked || tab.draftPrefix !== host.draftPrefix || !visible()) {
        releaseClosedChat(host, row.id)
        return
      }
      next.firstId = crypto.randomUUID()
      next.initialOptions = initial.onConnect
      await saveDraft(next, draft.value, files.value, nextSettings.value, [], undefined, false, messageOnly)
      if (disposed || cancelled() || host.revoked || tab.draftPrefix !== host.draftPrefix) {
        releaseClosedChat(host, row.id)
        return
      }
      host.sessions = [row, ...host.sessions.filter((s) => s.id !== row.id && s.id !== session.id)]
      cacheLibrary(host)
      await saveDraft(tab, '', [], {}, [])
      if (disposed || host.revoked || tab.draftPrefix !== host.draftPrefix) {
        releaseClosedChat(host, row.id)
        return
      }
      const reopen = visible() && !cancelled()
      closeChat(tab.key)
      if (reopen) openChat(next)
      else releaseClosedChat(host, row.id)
    } finally {
      working.value = false
    }
  }
  // Stop both polling loops after a short idle grace period. A busy or
  // uncertain send must still receive its receipt, approval and completion.
  watch(
    () =>
      !visible() &&
      // Before the first message a new Codex session may exist only in
      // its writer. Do not let the lease expire under a first draft.
      !(tab.firstId && writer.value.lease && !history.value.length) &&
      !preparing.value &&
      !acquiring.value &&
      !working.value &&
      !configuring.value &&
      !editingId.value &&
      !outgoing.length &&
      !running.value &&
      !approvals.value.length &&
      !writer.value.outbox?.length &&
      !writer.value.delivering &&
      !['opening', 'busy'].includes(writer.value.state) &&
      !['pending', 'busy'].includes(indicators[tab.key] ?? ''),
    (idle, _, cleanup) => {
      if (!idle) {
        // Core may have recycled the lease while this editor was asleep.
        if (paused.value) resuming.value = true
        paused.value = false
        return
      }
      const timeout = window.setTimeout(() => (paused.value = true), 15000)
      cleanup(() => clearTimeout(timeout))
    },
    { immediate: true },
  )
  // Core reports busy while configuring. Ignore that transient state between initial options.
  watch(
    [loaded, path, restoringDefaults, acquiring, () => host.policy, () => host.revoked, reload, paused],
    async (_, __, cleanup) => {
      let cancelled = false
      cleanup(() => {
        cancelled = true
      })
      if (
        paused.value ||
        !loaded.value ||
        !session.id ||
        host.revoked ||
        restoringDefaults.value ||
        acquiring.value
      )
        return
      let delay = 1000
      while (!cancelled) {
        try {
          // Capture the actual request base, not a local optimistic queue
          // that may be updated while the history request is in flight.
          const { outboxVersion, lease: previousLease, outbox, receipts } = writer.value
          const batch: Batch = historyLimit
            ? { cursor, reset: false, changes: [], writer: await api<Writer>(host, path.value + 'writer') }
            : await request<Batch>('updates', { cursor, outboxVersion })
          if (cancelled) return
          if (
            outboxVersion &&
            batch.writer.lease === previousLease &&
            batch.writer.outboxVersion === outboxVersion
          ) {
            batch.writer.outbox = outbox
            batch.writer.receipts = receipts
          }
          if (working.value && batch.writer.lease !== lease.value) {
            await wait(400)
            continue
          }
          apply(batch)
          resuming.value = false
          error.value = historyLimit
          delay = 1000
          await wait(writer.value.state === 'busy' ? 1200 : visible() ? 3000 : 10000)
        } catch (e) {
          if (cancelled) return
          if (e instanceof CoreError && e.code === 'session_unlisted' && tab.firstId) {
            error.value = e.message
            try {
              await recoverFirstDraft(() => cancelled)
            } catch (failure) {
              if (!cancelled) error.value = String(failure)
            }
            return
          }
          // An older Core after a host downgrade rejects unknown fields.
          if (!historyLimit && e instanceof CoreError && e.code === 'history_limit') {
            error.value = historyLimit = e.message || '历史记录超出读取上限，请稍后重新同步'
            continue
          }
          if (e instanceof CoreError && e.status === 400 && writer.value.outboxVersion) {
            delete writer.value.outboxVersion
            continue
          }
          error.value = String(e)
          await wait(delay)
          delay = Math.min(15000, delay * 2)
        }
      }
    },
    { immediate: true },
  )
  watch(
    [lease, () => host.policy, () => host.revoked, reconnect, paused, resuming],
    async (_, __, cleanup) => {
      let cancelled = false
      cleanup(() => {
        cancelled = true
      })
      const key = lease.value
      if (paused.value || resuming.value) return
      live.value = undefined
      streamError.value = ''
      if (!key || host.revoked) return
      let after = 0,
        offset = 0
      let statusEpoch: number | undefined
      const utf8 = new TextEncoder()
      while (!cancelled) {
        try {
          const old: Live | undefined = live.value
          const next: Live = await request<Live>('live', {
            lease: key,
            after,
            epoch: old?.epoch || 0,
            offset,
            activityVersion: old?.activityVersion,
            thoughtVersion: old?.thoughtVersion,
            planVersion: old?.planVersion,
          })
          if (cancelled || key !== lease.value) return
          const delta = next.text || ''
          offset = (next.append ? offset : 0) + utf8.encode(delta).length
          next.text = (next.append ? old?.text || '' : '') + delta
          if (
            old?.activityVersion &&
            next.activityVersion === old.activityVersion &&
            next.activity === undefined
          )
            next.activity = old.activity
          if (old?.thoughtVersion && next.thoughtVersion === old.thoughtVersion && next.thought === undefined)
            next.thought = old.thought
          if (old?.planVersion && next.planVersion === old.planVersion && next.plan === undefined)
            next.plan = old.plan
          after = next.version
          // /status has no transcript reply. Don't notify with an older answer.
          if (next.commandStatus && next.commandStatus.messageId !== old?.commandStatus?.messageId)
            statusEpoch = next.epoch
          live.value = next
          if (next.phase === 'idle' || next.activeTurn !== stoppingTurn.value) stoppingTurn.value = undefined
          if (next.activeTurn && next.phase !== 'idle') indicators[tab.key] = 'busy'
          if (
            next.phase === 'idle' &&
            (old?.activeTurn ||
              (indicators[tab.key] === 'busy' &&
                writer.value.state === 'ready' &&
                !writer.value.outbox?.length))
          ) {
            if (
              next.outcome === 'stopped' ||
              next.outcome === 'failed' ||
              (statusEpoch === next.epoch && !next.text) ||
              (!old && !next.turnId)
            )
              delete indicators[tab.key]
            else
              completed(
                tab,
                next.text || history.value.filter((m) => m.role === 'assistant').at(-1)?.text || '',
              )
          }
          const reloading = await restoreOptions(key, next)
          if (cancelled) return
          if (!reloading) preparing.value = false
          streamError.value = ''
          if (old && old.phase !== next.phase && next.phase === 'idle') refresh()
          await wait(after ? 50 : 900)
        } catch (e) {
          if (cancelled) return
          // Core may have finished a deferred close while this conversation was open again.
          if (e instanceof CoreError && e.status === 409) refresh()
          else {
            streamError.value = String(e)
            if (!tab.creation || (e instanceof CoreError && e.status === 501)) preparing.value = false
          }
          await wait(3000)
        }
      }
    },
    { immediate: true },
  )
  function attach(list: File[]) {
    if (draftLocked.value) return
    const all = files.value.concat(list)
    if (all.length > 9 || all.reduce((n, f) => n + f.size, 0) > 20 * 1024 * 1024)
      return notify('最多 9 个附件，合计不超过 20 MB')
    files.value = all
  }
  function accepted(item: Outgoing) {
    const local = item.local
    if (!local) return
    if (local.files.length && (!item.queue || !item.waiting)) item.uploads = local.files
    item.local = undefined
    const command = parseCommand(local.text)
    if (host.info.slashCommands === '1' && agent(project) === 'Antigravity' && command?.name === 'plan') {
      // Do not reapply a remembered approval mode after a deliberate toggle.
      pendingApproval = undefined
      attempted.add('mode')
    }
    if (
      host.info.slashCommands === '1' &&
      (command?.name === 'plan' || command?.name === 'status') &&
      !command.text
    ) {
      // Local commands do not create a persisted conversation or a reply.
      if (indicators[tab.key] === 'pending') delete indicators[tab.key]
      if (!disposed) void snapshot().catch(notify)
      return
    }
    tab.firstId = undefined
    if (indicators[tab.key] === 'pending') indicators[tab.key] = 'busy'
    if (session.title === '新会话')
      session.title =
        (command?.name === 'plan' ? command.text : local.text).slice(0, 44) || local.files[0]?.name || '新会话'
    session.updatedAt = new Date().toISOString()
    const row = host.sessions.find((v) => v.id === session.id)
    if (row) Object.assign(row, session)
    cacheLibrary(host)
    if (!disposed) void snapshot().catch(notify)
  }
  function forgetOutgoing(item: Outgoing) {
    const key = 'outgoing/' + item.requestId
    for (const other of outgoing) {
      if (other.after === key) other.after = item.messageId ?? item.after
    }
    const index = outgoing.indexOf(item)
    if (index >= 0) outgoing.splice(index, 1)
  }
  function cacheQueuePreview(id: string, list?: File[]) {
    const pics = list?.filter(isImageUpload)
    if (pics?.length) queuePreviews.set(id, pics)
  }
  function reconcile(state: Writer, added: Message[]) {
    const queue = new Map((state.outbox ?? []).map((m) => [m.id, m]))
    for (const id of [...queuePreviews.keys()]) {
      if (!queue.has(id) && !outgoing.some((o) => o.requestId === id)) queuePreviews.delete(id)
    }
    if ((!state.lease && !state.outboxVersion) || (!outgoing.length && !state.outbox?.length)) return
    let blocked = false
    const blockedIds = new Set<string>()
    for (const m of queue.values()) {
      if (blocked || (m.mode === 'queue' && state.delivering && state.delivering !== m.id)) {
        blockedIds.add(m.id)
      }
      blocked ||= !!m.failed
    }
    for (const item of [...outgoing]) {
      const id = item.requestId
      const queued = queue.get(id)
      const receipt = state.receipts?.[id]
      if (receipt) {
        item.confirmed = true
        item.messageId = receipt
        item.waiting = false
        accepted(item)
      } else if (queued) {
        item.queue = queued
        const stayInQueue =
          item.waiting ||
          (!item.messageId &&
            state.delivering !== id &&
            !queued.attempting &&
            (blockedIds.has(id) || queued.mode === 'queue'))
        if (stayInQueue) {
          cacheQueuePreview(id, item.local?.files ?? item.uploads)
          accepted(item)
          forgetOutgoing(item)
          continue
        }
        if (state.delivering === id || queued.attempting) {
          if (state.delivering === id && state.deliveringMessageId) item.messageId = state.deliveringMessageId
          item.waiting = false
        }
        accepted(item)
      } else if (item.queue && !item.confirmed && state.receipts) {
        // Removed or taken back for editing while the transcript was open.
        forgetOutgoing(item)
        continue
      }
    }
    if (added.length && outgoing.length) matchEchoes(outgoing, added, state)
    if (!outgoing.some((item) => item.confirmed || (!state.receipts && item.messageId))) return
    const seen = new Set(history.value.filter((m) => m.role === 'user').map((m) => m.id))
    for (const item of [...outgoing]) {
      // Local commands can have a receipt without a transcript entry.
      const command =
        (agent(project) === 'Codex' && requiresIdle(item.text)) || item.messageId?.startsWith('orbit-plan-')
      if (item.confirmed && (command || (item.messageId && seen.has(item.messageId)))) forgetOutgoing(item)
      else if (!state.receipts && !queue.has(item.requestId) && item.messageId && seen.has(item.messageId)) {
        accepted(item)
        forgetOutgoing(item)
      }
    }
  }
  async function action(name: string, body: object = {}) {
    if (working.value) return
    if (name === 'stop') {
      const turn = stopTurn.value
      if (!turn) return
      stoppingTurn.value = turn
      body = { turn }
    }
    working.value = true
    try {
      if (name === 'outbox' && !lease.value) await acquireWriter()
      await request(name, { lease: lease.value, ...body })
    } catch (e) {
      if (name === 'stop') stoppingTurn.value = undefined
      notify(e)
    } finally {
      working.value = false
      refresh()
    }
  }

  let restoreLease = '',
    attempted = new Set<string>()
  let modelRestore: Settings | undefined
  let pendingApproval: string | undefined
  function sessionDefaults() {
    return {
      ...approvalDefaults(host.id, agent(project)),
      ...(tab.firstId ? tab.initialOptions : undefined),
    }
  }
  async function restoreOptions(key: string, next: Live) {
    if (!visible() && !preparing.value) return
    if (restoreLease !== key) {
      restoreLease = key
      attempted = new Set()
      modelRestore = undefined
    }
    if (
      working.value ||
      configuring.value ||
      editingId.value ||
      next.phase !== 'idle' ||
      !next.options?.length ||
      approvals.value.length ||
      writer.value.state !== 'ready' ||
      writer.value.outbox?.length ||
      unconfirmed.value.some((m) => m.uncertain)
    )
      return
    // A queued approval can become a preference only after the writer
    // actually reports it. A receipt alone just means the item was accepted.
    if (pendingApproval && !messageOnly && !host.revoked && tab.draftPrefix === host.draftPrefix) {
      if (next.options.some((o) => o.configId === 'mode' && o.currentValue === pendingApproval)) {
        rememberApproval(host.id, agent(project), pendingApproval)
        pendingApproval = undefined
      } else if (!nextSettings.value.mode) pendingApproval = undefined
    }
    const wanted = { ...sessionDefaults(), ...modelRestore, ...(messageOnly ? {} : nextSettings.value) }
    for (const id of promptSettingOrder) {
      const option = next.options.find((o) => o.configId === id),
        value = wanted[id]
      if (!option || !value || attempted.has(id) || !option.options?.some((o) => o.value === value)) continue
      attempted.add(id)
      // An explicit /plan has priority over the last remembered approval setting.
      if (
        id === 'mode' &&
        agent(project) === 'Antigravity' &&
        option.currentValue === 'plan' &&
        !nextSettings.value.mode
      )
        continue
      if (option.currentValue === value) continue
      configuring.value = true
      try {
        await request('config', { lease: key, configId: id, value })
      } catch {
        notify('未能恢复会话设置，请核对当前选项')
      } finally {
        configuring.value = false
        if (lease.value === key) reconnect.value++
      }
      // Wait for the updated options before enabling the first send.
      return true
    }
    // Model-dependent choices may disappear on the refreshed option list.
    // Show the writer's actual values instead of submitting a stale combination.
    if (!messageOnly && (modelRestore || nextSettings.value.model || tab.initialOptions)) {
      const unsupported = ['reasoning_effort', 'fast-mode'].filter((id) => {
        const value = wanted[id]
        const option = next.options?.find((o) => o.configId === id)
        return value && option?.currentValue !== value && !option?.options.some((o) => o.value === value)
      })
      if (unsupported.length) {
        for (const id of unsupported) delete nextSettings.value[id]
        notify('当前模型不支持原来的思考程度或速度，请核对会话设置')
      }
    }
    tab.initialOptions = undefined
    modelRestore = undefined
    if (
      !messageOnly &&
      Object.keys(nextSettings.value).length &&
      Object.entries(nextSettings.value).every(([id, v]) =>
        next.options?.some((o) => o.configId === id && o.currentValue === v),
      )
    ) {
      nextSettings.value = {}
    }
  }
  async function selectSetting(configId: string, value: string) {
    if (resuming.value || !lease.value || working.value || configuring.value) return
    if (messageOnly) {
      nextSettings.value = { ...nextSettings.value, [configId]: value }
      return
    }
    const choice = engineSelection(agent(project), live.value?.options, nextSettings.value, configId, value)
    if (configId !== 'mode' && !choice) return
    if (running.value || writer.value.state === 'busy' || writer.value.outbox?.length) {
      // A queued predecessor may switch models before the next send.
      // Keep the entire selection the user just saw, as on mobile.
      const settings = { ...nextSettings.value, ...choice?.selected, [configId]: value }
      const mode = live.value?.options?.find((o) => o.configId === 'mode')?.currentValue
      if (!settings.mode && mode) settings.mode = mode
      nextSettings.value = settings
      attempted.clear()
      if (configId === 'model') modelRestore = choice?.selected
      if (configId === 'mode') pendingApproval = value
      if (!host.revoked && tab.draftPrefix === host.draftPrefix) choice?.confirm()
      return
    }
    working.value = true
    try {
      const key = lease.value
      const accepted = await request<boolean>('config', { lease: key, configId, value })
      if (!accepted) throw Error('电脑未确认设置，请重试')
      if (host.revoked || tab.draftPrefix !== host.draftPrefix) return
      if (configId === 'mode') {
        pendingApproval = undefined
        rememberApproval(host.id, agent(project), value)
      } else choice?.confirm()
      if (key !== lease.value) return
      // The config acknowledgement may arrive before the live update.
      // A second selection must include this first confirmed change.
      const option = live.value?.options?.find((o) => o.configId === configId)
      if (option) option.currentValue = value
      if (configId === 'model') {
        modelRestore = choice?.selected
        attempted.clear()
        preparing.value = true
      }
      if (nextSettings.value[configId]) delete nextSettings.value[configId]
      attempted.add(configId)
    } catch (e) {
      notify(e)
    } finally {
      working.value = false
      resync()
    }
  }
  async function editQueue(item: QueueItem) {
    if (working.value || !loaded.value) return
    working.value = true
    editingQueueId.value = item.id
    try {
      if (
        (draft.value || files.value.length) &&
        !(await confirmAction('替换当前草稿？', '将取回排队消息和附件，覆盖此对话里现有的草稿。', '替换'))
      )
        return
      const key = await acquireWriter()
      const attachments = await queueFiles(tab, path.value, item, key)
      if (disposed || lease.value !== key || !writer.value.outbox?.some((m) => m.id === item.id))
        throw Error('队列已改变，请重新检查')
      // Write before removal so a crash between the two operations can be reconciled by ID.
      clearTimeout(draftTimer)
      draftTimer = 0
      await saveDraft(tab, item.text, attachments, item.settings || {}, unconfirmed.value, item.id)
      try {
        await request('outbox', { lease: key, id: item.id, action: 'remove' })
      } catch (e) {
        if (e instanceof CoreError && e.status < 500) await snapshot()
        else {
          draft.value = item.text
          files.value = attachments
          nextSettings.value = item.settings || {}
          messageOnly = true
          modelRestore = undefined
          pendingApproval = undefined
          editingId.value = item.id
          editChanged = false
        }
        throw e
      }
      draft.value = item.text
      files.value = attachments
      nextSettings.value = item.settings || {}
      messageOnly = true
      modelRestore = undefined
      pendingApproval = undefined
      editingId.value = undefined
      editChanged = false
      delete writer.value.outboxVersion
      writer.value.outbox = writer.value.outbox?.filter((m) => m.id !== item.id)
      queuePreviews.delete(item.id)
      const edited = outgoing.find((m) => m.requestId === item.id)
      if (edited) forgetOutgoing(edited)
      await snapshot()
    } catch (e) {
      notify(e)
    } finally {
      editingQueueId.value = undefined
      working.value = false
      refresh()
    }
  }
  const stopTurn = computed(() =>
    running.value &&
    lease.value &&
    !hasDraft.value &&
    !working.value &&
    !configuring.value &&
    !stoppingTurn.value
      ? live.value?.activeTurn
      : undefined,
  )
  const canSubmit = computed(
    () =>
      loaded.value &&
      !resuming.value &&
      !preparing.value &&
      !editingId.value &&
      !working.value &&
      !configuring.value &&
      !error.value &&
      ['available', 'ready', 'busy'].includes(writer.value.state),
  )
  const canSend = computed(() => canSubmit.value && hasDraft.value)
  // Side questions and goal controls have their own lifecycle. Only obtaining
  // a missing lease competes with the main editor; polling never locks it.
  async function commandRequest<T>(
    name: 'side' | 'goal',
    body: { action: string; requestId?: string; text?: string },
  ) {
    if (host.info.slashCommands !== '1') throw Error('请先更新电脑上的 Orbit Core')
    const id = session.id
    let key = lease.value
    if (!key) {
      if (!canSubmit.value || !id) throw Error('请等待对话连接后重试')
      working.value = true
      const connecting = acquireWriter()
      pendingWrite = connecting.catch(() => undefined)
      try {
        key = await connecting
      } catch (e) {
        handleConflict(e)
        throw e
      } finally {
        working.value = false
      }
    }
    const current = () => !disposed && key === lease.value && id === session.id && !host.revoked
    if (!current()) throw Error('对话已变化，请重新打开')
    if (name === 'goal') {
      const state = live.value ?? (await request<Live>('live', { lease: key, after: 0 }))
      if (!current() || !state.goalActions?.some((a) => a === body.action))
        throw Error('当前对话不支持这项目标操作')
    }
    const response = await request<T>(name, { lease: key, ...body })
    if (!current()) throw Error('对话已变化，请重新打开')
    return response
  }
  function clearCommand(value: string) {
    if (draft.value !== value || files.value.length) return
    clearingCommand = true
    draft.value = ''
    clearingCommand = false
  }
  function send(alternate = false) {
    if (!canSend.value) return
    const original = { text: draft.value, settings: nextSettings.value, messageOnly }
    const text = original.text.trim()
    if (new TextEncoder().encode(text).length > 32768) return notify('消息不能超过 32 KB')
    if (
      (live.value?.canSetGoal || (!lease.value && agent(project) === 'Codex')) &&
      /^\/goal(?:\s|$)/.test(text) &&
      (files.value.length || text.slice(5).trim().length > 4000)
    )
      return notify('目标只支持 4000 个字符以内的文字')
    // On first send the live stream cannot restore preferences before delivery.
    // Freeze them with the request ID so Core applies and verifies them before this prompt.
    const mode =
      alternate && !queueOnly.value ? (delivery.value === 'queue' ? 'steer' : 'queue') : delivery.value
    const earlierSettings =
      !!writer.value.outbox?.some((item) => item.settings) || unconfirmed.value.some((item) => item.settings)
    if (lease.value && mode === 'queue' && earlierSettings && !live.value?.options?.length)
      return notify('正在同步会话设置，请稍后再发送')
    const settings = promptSettings(
      mode,
      original.settings,
      live.value?.options,
      earlierSettings,
      !lease.value && host.info.queuedSettings === '1' ? sessionDefaults() : undefined,
    )
    // AGY uses mode for /plan. A queued follow-up should inherit the
    // preceding toggle unless the user explicitly selected a new value.
    if (
      agent(project) === 'Antigravity' &&
      !original.settings.mode &&
      writer.value.outbox?.some((item) => parseCommand(item.text)?.name === 'plan')
    )
      delete settings.mode
    const hasSettings = !!Object.keys(settings).length
    if (hasSettings && host.info.queuedSettings !== '1')
      return notify('当前 Core 不支持带设置排队，请等待空闲')
    const local: LocalSend = {
      requestId: crypto.randomUUID(),
      mode: hasSettings ? 'queue' : mode,
      settings: hasSettings ? settings : undefined,
      text,
      files: files.value.slice(),
    }
    // Detach synchronously, before takeover, attachment encoding or any network request.
    const item = reactive<Outgoing>({
      requestId: local.requestId,
      text,
      local,
      after: messages.value.at(-1)?.id,
      historyAnchor: history.value.at(-1)?.id,
      waiting:
        local.mode === 'queue' &&
        (running.value || writer.value.state === 'busy' || !!writer.value.outbox?.length),
    })
    outgoing.push(item)
    messageOnly = false
    modelRestore = undefined
    draft.value = ''
    files.value = []
    nextSettings.value = {}
    pendingWrite = deliver(item, original)
  }

  async function deliver(item: Outgoing, original?: { text: string; settings: Settings; messageOnly: boolean }) {
    const local = item.local
    if (!local || !canSubmit.value) return
    const { requestId, text, mode, settings } = local
    working.value = true
    sending.value = true
    local.failure = undefined
    let submitted = false
    try {
      // A pending send and the next editable draft share one atomic, encrypted snapshot.
      await snapshot()
      if (host.revoked || !item.local) return
      const key = await acquireWriter()
      const images = [],
        attachments = []
      for (const f of local.files) {
        const data = await base64(f)
        if (isImageUpload(f)) images.push({ type: 'image', mimeType: f.type, data })
        else attachments.push({ name: f.name, data })
      }
      if (host.revoked || !item.local) return
      if (key !== lease.value) throw Error('会话已变化，请重新核对消息')
      submitted = true
      indicators[tab.key] = 'pending'
      const result = await request<QueueItem | { messageId: string }>('prompts', {
        lease: key,
        requestId,
        mode,
        settings,
        text,
        images,
        files: attachments,
      })
      // An updates response can acknowledge this exact request before the POST returns.
      if (!item.local) return
      if ('messageId' in result) {
        item.confirmed = true
        item.messageId = result.messageId
        item.waiting = false
      } else {
        cacheQueuePreview(requestId, local.files)
        item.queue = result
        delete writer.value.outboxVersion
        if (!writer.value.outbox?.some((m) => m.id === requestId))
          writer.value.outbox = [...(writer.value.outbox || []), result]
      }
      accepted(item)
      reconcile(writer.value, [])
      if (disposed) await snapshot().catch(notify)
    } catch (e) {
      if (!item.local) return
      if (e instanceof CoreError && e.code === 'request_withdrawn') {
        forgetOutgoing(item)
        if (indicators[tab.key] === 'pending' && !unconfirmed.value.some((m) => m.uncertain))
          delete indicators[tab.key]
        await snapshot().catch(notify)
        notify('这条消息已撤回，原请求不会重新发送')
        return
      }
      local.uncertain = !!local.uncertain || (submitted && (!(e instanceof CoreError) || e.status >= 500))
      local.failure = String(e)
      if (
        handleConflict(e) &&
        original !== undefined &&
        !draft.value &&
        !files.value.length &&
        !Object.keys(nextSettings.value).length
      ) {
        // The other writer won the race. Never overwrite a new draft typed during the request.
        draft.value = original.text
        files.value = local.files
        nextSettings.value = original.settings
        messageOnly = original.messageOnly
        forgetOutgoing(item)
      }
      if (!local.uncertain && indicators[tab.key] === 'pending') delete indicators[tab.key]
      await snapshot().catch(notify)
    } finally {
      sending.value = false
      working.value = false
      if (!disposed) refresh()
    }
  }
  function retrySend(id: string) {
    const item = outgoing.find((m) => m.requestId === id)
    const command = item?.local && parseCommand(item.local.text)
    if (command?.name === 'btw' || command?.control || item?.local?.text.trim() === '/')
      return notify('请先编辑这条消息，再从输入框发送命令')
    if (item?.local?.failure) pendingWrite = deliver(item)
  }
  async function editFailed(id: string) {
    const item = outgoing.find((m) => m.requestId === id)
    if (working.value || !item?.local?.failure) return
    if (
      (hasDraft.value || Object.keys(nextSettings.value).length) &&
      !(await confirmAction('替换当前草稿？', '将这条消息和附件放回输入框，覆盖现有草稿。', '替换'))
    )
      return
    if (disposed || working.value || !item.local?.failure || !outgoing.includes(item)) return
    draft.value = item.local.text
    files.value = item.local.files
    nextSettings.value = item.local.settings || {}
    messageOnly = true
    modelRestore = undefined
    pendingApproval = undefined
    forgetOutgoing(item)
    if (indicators[tab.key] === 'pending' && !unconfirmed.value.some((m) => m.uncertain))
      delete indicators[tab.key]
    await snapshot().catch(notify)
  }
  return {
    path,
    preparing,
    externalBusy,
    prepareTools,
    editingId,
    writer,
    live,
    running,
    messages,
    visibleQueue,
    approvals,
    draft,
    files,
    attach,
    action,
    commandRequest,
    clearCommand,
    send,
    hasDraft,
    sending,
    stopTurn,
    stoppingTurn,
    working,
    canSend,
    draftLocked,
    canSubmit,
    retrySend,
    editFailed,
    error,
    streamError,
    refresh: resync,
    suggestion,
    delivery,
    queueOnly,
    selectSetting,
    editQueue,
    nextSettings,
    loaded,
    cached,
    configuring,
  }
}
