import { computed, ref, watch, onBeforeUnmount } from 'vue'
import {
  base64,
  requiresIdle,
  queueFiles,
  loadDraft,
  saveDraft,
  unpackFile,
  type Settings,
  type QueueItem,
  type Pending,
} from './drafts'
import { beforeClose, load, save } from './store'
import { confirmAction } from './confirm'
import { completed, preferences } from './preferences'
import {
  api,
  CoreError,
  notify,
  type Tab,
  wait,
  agent,
  defaults,
  rememberSettings,
  indicators,
  cacheLibrary,
} from './workspace'

export interface Message {
  id: string
  role: string
  text: string
  append?: boolean
  images?: string[]
  files?: string[]
}
interface Approval {
  id: string
  title: string
  detail?: string
  options: { optionId: string; name: string }[]
}
interface Writer {
  state: string
  lease?: string
  permissions?: Approval[]
  receipts?: Record<string, string>
  delivering?: string
  outbox?: QueueItem[]
  suggestion?: { replyId: string; text: string }
  serialDelivery?: boolean
}
interface Batch {
  cursor: string
  reset: boolean
  changes: Message[]
  writer: Writer
}
interface Live {
  version: number
  phase: string
  planMode?: boolean
  canSetGoal?: boolean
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
  activity?: { id: string; title: string; status: string }[]
  options?: { configId: string; currentValue: string; options: { value: string; name: string }[] }[]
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
  const { host, session } = tab
  const path = 'sessions/' + session.id + '/'
  const writer = ref<Writer>({ state: 'loading' })
  const history = ref<Message[]>([])
  const live = ref<Live>()
  const error = ref(''),
    streamError = ref(''),
    working = ref(false)
  const draft = ref(''),
    files = ref<File[]>([])
  const retry = ref(false)
  const reload = ref(0)
  let cursor = '',
    pending: Pending | undefined,
    editingId: string | undefined,
    disposed = false
  let cacheTimer = 0
  const loaded = ref(false),
    nextSettings = ref<Settings>({}),
    cached = ref(false)
  const cacheName = 'history/' + session.id
  let draftTimer = 0
  function flushDraft() {
    if (draftTimer) void snapshot().catch(notify)
    if (cacheTimer) cacheHistory()
  }
  beforeClose.add(flushDraft)
  function snapshot() {
    clearTimeout(draftTimer)
    draftTimer = 0
    if (!loaded.value || host.revoked) return Promise.resolve()
    return saveDraft(tab, draft.value, files.value, nextSettings.value, pending, editingId)
  }
  watch(
    [draft, files, nextSettings],
    () => {
      if (!loaded.value || disposed) return
      clearTimeout(draftTimer)
      draftTimer = window.setTimeout(() => void snapshot().catch(notify), 320)
    },
    { deep: true, flush: 'sync' },
  )
  async function restore() {
    try {
      const [item, rows] = await Promise.all([
        loadDraft(tab),
        load<Message[]>(host.id, cacheName).catch(notify),
      ])
      if (disposed || host.revoked) return
      if (rows?.length) {
        history.value = rows
        cached.value = true
      }
      if (item) {
        draft.value = item.text
        files.value = item.files.map(unpackFile)
        nextSettings.value = item.settings || {}
        pending = item.pending
        retry.value = !!pending
        editingId = item.edit
        if (pending) indicators[tab.key] = 'pending'
        if (editingId) notify('上次编辑未确认，请核对队列后再发送')
      }
      loaded.value = true
    } catch (e) {
      error.value = String(e)
    }
  }
  void restore()
  function cacheHistory() {
    clearTimeout(cacheTimer)
    cacheTimer = 0
    if (!host.revoked && loaded.value && !cached.value)
      void save(host.id, cacheName, recentHistory(history.value)).catch(notify)
  }
  onBeforeUnmount(() => {
    disposed = true
    beforeClose.delete(flushDraft)
    flushDraft()
  })
  const queueOnly = computed(
    () =>
      agent(tab.project) === 'Antigravity' ||
      writer.value.serialDelivery ||
      requiresIdle(draft.value) ||
      !!Object.keys(nextSettings.value).length,
  )
  const delivery = computed(() => pending?.mode || (queueOnly.value ? 'queue' : preferences.delivery))
  const suggestion = computed(() => {
    const last = history.value.at(-1),
      s = writer.value.suggestion
    return !draft.value &&
      !files.value.length &&
      !retry.value &&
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
  const refresh = () => reload.value++
  function resync() {
    if (!loaded.value) void restore()
    refresh()
    reconnect.value++
  }
  const request = <T>(method: string, body: object) => api<T>(host, path + method, body)
  const lease = computed(() => writer.value.lease)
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
  const messages = computed(() => {
    const rows = history.value.slice()
    const tip = live.value
    if (tip?.text) {
      const index = tip.messageId ? rows.findIndex((m) => m.id === tip.messageId) : -1
      if (index >= 0) {
        if (tip.text.length > rows[index].text.length && tip.text.startsWith(rows[index].text)) {
          rows[index] = { ...rows[index], text: tip.text }
        }
      } else if (rows.at(-1)?.text !== tip.text && (running.value || tip.messageId)) {
        rows.push({ id: tip.messageId || 'live', text: tip.text, role: 'assistant' })
      }
    }
    return rows
  })
  function apply(batch: Batch) {
    if (cached.value && !cursor) {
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
    if (
      pending &&
      !working.value &&
      (batch.writer.receipts?.[pending.requestId] ||
        batch.writer.outbox?.some((m) => m.id === pending?.requestId))
    )
      accepted()
    if (editingId && !working.value && batch.writer.lease) {
      if (batch.writer.outbox?.some((m) => m.id === editingId) || batch.writer.receipts?.[editingId]) {
        draft.value = ''
        files.value = []
        nextSettings.value = {}
        notify('原消息仍在队列中或已经发送')
      }
      editingId = undefined
      void snapshot().catch(notify)
    }
    if (!retry.value && indicators[tab.key] === 'busy' && !batch.writer.lease) {
      const last = history.value.at(-1)
      if (last?.role === 'assistant' && batch.writer.state === 'available') completed(tab, last.text)
      else delete indicators[tab.key]
    }
  }
  // A late read must not roll back a newer lease or a different tab's cursor.
  watch(
    [loaded, () => host.policy, () => host.revoked, reload],
    async (_, __, cleanup) => {
      let cancelled = false
      cleanup(() => {
        cancelled = true
      })
      if (!loaded.value || host.revoked) return
      let delay = 1000
      while (!cancelled) {
        try {
          const batch = await request<Batch>('updates', { cursor })
          if (cancelled) return
          if (working.value && batch.writer.lease !== lease.value) {
            await wait(400)
            continue
          }
          apply(batch)
          error.value = ''
          delay = 1000
          await wait(writer.value.state === 'busy' ? 1200 : visible() ? 3000 : 10000)
        } catch (e) {
          if (cancelled) return
          error.value = String(e)
          await wait(delay)
          delay = Math.min(15000, delay * 2)
        }
      }
    },
    { immediate: true },
  )
  watch(
    [lease, () => host.policy, () => host.revoked, reconnect],
    async (_, __, cleanup) => {
      let cancelled = false
      cleanup(() => {
        cancelled = true
      })
      const key = lease.value
      live.value = undefined
      streamError.value = ''
      if (!key || host.revoked) return
      let after = 0,
        offset = 0
      const utf8 = new TextEncoder()
      while (!cancelled) {
        try {
          const old: Live | undefined = live.value
          const next: Live = await request<Live>('live', {
            lease: key,
            after,
            epoch: old?.epoch || 0,
            offset,
          })
          if (cancelled || key !== lease.value) return
          const delta = next.text || ''
          offset = (next.append ? offset : 0) + utf8.encode(delta).length
          next.text = (next.append ? old?.text || '' : '') + delta
          after = next.version
          live.value = next
          if (next.activeTurn && next.phase !== 'idle') indicators[tab.key] = 'busy'
          if (
            next.phase === 'idle' &&
            (old?.activeTurn ||
              (indicators[tab.key] === 'busy' &&
                writer.value.state === 'ready' &&
                !writer.value.outbox?.length))
          ) {
            if (next.outcome === 'stopped' || next.outcome === 'failed' || (!old && !next.turnId))
              delete indicators[tab.key]
            else
              completed(
                tab,
                next.text || history.value.filter((m) => m.role === 'assistant').at(-1)?.text || '',
              )
          }
          await restoreOptions(key, next)
          streamError.value = ''
          if (old && old.phase !== next.phase && next.phase === 'idle') refresh()
          await wait(after ? 50 : 900)
        } catch (e) {
          if (cancelled) return
          streamError.value = String(e)
          if (e instanceof CoreError && e.status === 409) refresh()
          await wait(3000)
        }
      }
    },
    { immediate: true },
  )
  function attach(list: File[]) {
    if (!loaded.value || retry.value || working.value) return
    const all = files.value.concat(list)
    if (all.length > 9 || all.reduce((n, f) => n + f.size, 0) > 20 * 1024 * 1024)
      return notify('最多 9 个附件，合计不超过 20 MB')
    files.value = all
  }
  function accepted() {
    retry.value = false
    if (pending?.settings) rememberSettings(tab, pending.settings)
    pending = undefined
    nextSettings.value = {}
    if (indicators[tab.key] === 'pending') indicators[tab.key] = 'busy'
    if (session.title === '新会话')
      session.title = draft.value.trim().slice(0, 44) || files.value[0]?.name || '新会话'
    session.updatedAt = new Date().toISOString()
    draft.value = ''
    files.value = []
    const row = host.sessions.find((v) => v.id === session.id)
    if (row) Object.assign(row, session)
    cacheLibrary(host)
    void snapshot().catch(notify)
  }
  async function action(name: string, body: object = {}) {
    if (working.value) return
    working.value = true
    try {
      if (name === 'takeover') writer.value = await request<Writer>(name, {})
      else {
        await request(name, { lease: lease.value, ...body })
        if (name === 'release') writer.value = { state: 'available' }
      }
    } catch (e) {
      notify(e)
    } finally {
      working.value = false
      refresh()
    }
  }

  const order = ['model', 'reasoning_effort', 'fast-mode', 'mode']
  const configuring = ref(false)
  let restoreLease = '',
    attempted = new Set<string>()
  async function restoreOptions(key: string, next: Live) {
    if (!visible()) return
    if (restoreLease !== key) {
      restoreLease = key
      attempted = new Set()
    }
    if (
      working.value ||
      configuring.value ||
      next.phase !== 'idle' ||
      !next.options?.length ||
      approvals.value.length ||
      writer.value.state !== 'ready' ||
      writer.value.outbox?.length ||
      retry.value
    )
      return
    const wanted = { ...defaults(tab), ...nextSettings.value }
    for (const id of order) {
      const option = next.options.find((o) => o.configId === id),
        value = wanted[id]
      if (!option || !value || attempted.has(id) || !option.options?.some((o) => o.value === value)) continue
      attempted.add(id)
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
      return
    }
    if (
      Object.keys(nextSettings.value).length &&
      Object.entries(nextSettings.value).every(([id, v]) =>
        next.options?.some((o) => o.configId === id && o.currentValue === v),
      )
    ) {
      rememberSettings(tab, nextSettings.value)
      nextSettings.value = {}
    }
  }
  async function selectSetting(configId: string, value: string) {
    if (!lease.value || working.value || retry.value || configuring.value) return
    if (running.value || writer.value.state === 'busy' || writer.value.outbox?.length) {
      const settings = { ...nextSettings.value, [configId]: value }
      const mode = live.value?.options?.find((o) => o.configId === 'mode')?.currentValue
      if (!settings.mode && mode) settings.mode = mode
      nextSettings.value = settings
      attempted.clear()
      return
    }
    working.value = true
    try {
      await request('config', { lease: lease.value, configId, value })
      rememberSettings(tab, { [configId]: value })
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
    const key = lease.value
    if (!key || working.value || retry.value || !loaded.value) return
    working.value = true
    try {
      if (
        (draft.value || files.value.length) &&
        !(await confirmAction('替换当前草稿？', '将取回排队消息和附件，覆盖此对话里现有的草稿。', '替换'))
      )
        return
      const attachments = await queueFiles(tab, path, item, key)
      if (disposed || lease.value !== key || !writer.value.outbox?.some((m) => m.id === item.id))
        throw Error('队列已改变，请重新检查')
      // Write before removal so a crash between the two operations can be reconciled by ID.
      clearTimeout(draftTimer)
      draftTimer = 0
      await saveDraft(tab, item.text, attachments, item.settings || {}, undefined, item.id)
      try {
        await request('outbox', { lease: key, id: item.id, action: 'remove' })
      } catch (e) {
        if (e instanceof CoreError && e.status < 500) await snapshot()
        else {
          editingId = item.id
          draft.value = item.text
          files.value = attachments
          nextSettings.value = item.settings || {}
        }
        throw e
      }
      draft.value = item.text
      files.value = attachments
      nextSettings.value = item.settings || {}
      writer.value.outbox = writer.value.outbox?.filter((m) => m.id !== item.id)
      await snapshot()
    } catch (e) {
      notify(e)
    } finally {
      working.value = false
      refresh()
    }
  }
  const canSend = computed(
    () =>
      loaded.value &&
      !editingId &&
      !working.value &&
      !configuring.value &&
      !error.value &&
      ['available', 'ready', 'busy'].includes(writer.value.state) &&
      !!(draft.value.trim() || files.value.length),
  )
  async function send(alternate = false) {
    if (!canSend.value) return
    const text = draft.value.trim()
    if (new TextEncoder().encode(text).length > 32768) return notify('消息不能超过 32 KB')
    if (
      live.value?.canSetGoal &&
      /^\/goal(?:\s|$)/.test(text) &&
      (files.value.length || text.slice(5).trim().length > 4000)
    )
      return notify('目标只支持 4000 个字符以内的文字')
    if (Object.keys(nextSettings.value).length && host.info.queuedSettings !== '1')
      return notify('当前 Core 不支持带设置排队，请等待空闲')
    working.value = true
    let submitted = false
    const wasRetry = retry.value
    try {
      if (!lease.value) writer.value = await request<Writer>('takeover', {})
      if (!lease.value) throw Error('正在接手，稍后再试')
      const key = lease.value
      const images = [],
        attachments = []
      for (const f of files.value) {
        const data = await base64(f)
        if (['image/jpeg', 'image/png', 'image/gif'].includes(f.type))
          images.push({ type: 'image', mimeType: f.type, data })
        else attachments.push({ name: f.name, data })
      }
      const mode =
        alternate && !queueOnly.value ? (delivery.value === 'queue' ? 'steer' : 'queue') : delivery.value
      pending ??= {
        requestId: crypto.randomUUID(),
        mode,
        settings: Object.keys(nextSettings.value).length ? { ...nextSettings.value } : undefined,
      }
      await snapshot()
      if (host.revoked || disposed || key !== lease.value) throw Error('会话已变化，请重新核对草稿')
      submitted = true
      indicators[tab.key] = 'pending'
      const result = await request<QueueItem>('prompts', {
        lease: key,
        ...pending,
        text,
        images,
        files: attachments,
      })
      if (result.id && result.mode === 'queue' && !writer.value.outbox?.some((i) => i.id === result.id)) {
        writer.value.outbox = [...(writer.value.outbox || []), result]
      }
      accepted()
    } catch (e) {
      retry.value = wasRetry || (submitted && (!(e instanceof CoreError) || e.status >= 500))
      if (!retry.value) {
        pending = undefined
        if (indicators[tab.key] === 'pending') delete indicators[tab.key]
      }
      await snapshot().catch(notify)
      notify(e)
    } finally {
      working.value = false
      refresh()
    }
  }
  function discardRetry() {
    if (working.value) return
    pending = undefined
    retry.value = false
    if (indicators[tab.key] === 'pending') delete indicators[tab.key]
    void snapshot().catch(notify)
  }
  return {
    path,
    writer,
    live,
    running,
    messages,
    approvals,
    draft,
    files,
    attach,
    action,
    send,
    working,
    canSend,
    retry,
    discardRetry,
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
