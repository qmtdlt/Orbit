import { load, save, purge } from './store'
import { computed, nextTick, reactive, ref, watch } from 'vue'
import { invoke } from '@tauri-apps/api/core'
import codex from './assets/codex.png'
import agy from './assets/antigravity.png'

export const icons = { Codex: codex, Antigravity: agy }
export type Agent = keyof typeof icons
export const policies = { automatic: '智能选择', lanOnly: '仅局域网', tailscaleOnly: '仅 Tailscale' }
export interface Device {
  id: string
  name: string
  origin: string
  local: boolean
  os: string
  policy: keyof typeof policies
  user: string
  port: number
  shared?: string
  // A name never implies a shared credential. Empty pending means "clear nickname".
  workspaceLabel?: {
    host: string
    title: string
    original: string
    version?: number
    nickname?: string
    pending?: string
  }
  manual?: string
  revoked?: boolean
  writeScope?: string
  draftPrefix?: string
}
export interface Project {
  id: string
  name: string
  path: string
  count: number
}
export interface Session {
  id: string
  projectId: string
  title: string
  updatedAt: string
}
interface FirstDraft extends Session {
  localId: string
  provider: Agent
}
interface Library {
  projects: Project[]
  sessions: Session[]
  unavailableAgents?: Agent[]
  removedProjects?: Project[]
}
export interface Host extends Device, Library {
  info: Record<string, string>
  route: string
  error: string
  loading: boolean
  revoked: boolean
  firstDrafts: FirstDraft[]
}
export interface Place {
  host: Host
  project: Project
}
export interface Tab extends Place {
  key: string
  session: Session
  draftPrefix?: string
  firstId?: string
  // Keep the editor mounted when Core assigns the real session ID.
  creation?: { editorId: string; error: string; hasDraft?: boolean }
}
export const agent = (p: Project): Agent => (p.id.startsWith('agy-') ? 'Antigravity' : 'Codex')
export const folder = (p: Project) =>
  agent(p) === 'Antigravity' ? p.name.replace(/ · Antigravity$/, '') : p.name
export const agents = (h: Host): Agent[] =>
  h.info.agent?.includes('Antigravity') ? ['Codex', 'Antigravity'] : ['Codex']
export const wait = (ms: number) => new Promise<void>((resolve) => setTimeout(resolve, ms))
export const notice = ref('')
let timer = 0
export function notify(message: unknown) {
  notice.value = String(message)
  clearTimeout(timer)
  timer = window.setTimeout(() => (notice.value = ''), 4200)
}
export function makeHost(d: Device): Host {
  return reactive({
    ...d,
    policy: d.policy ?? 'automatic',
    port: d.port || 22,
    user: d.user || '',
    info: {},
    route: '',
    error: '',
    loading: false,
    revoked: d.revoked || false,
    projects: [],
    sessions: [],
    firstDrafts: [],
  }) as Host
}
const storage = 'orbit.devices.v1'
export const hosts = ref<Host[]>(
  (JSON.parse(localStorage.getItem(storage) || '[]') as Device[]).map(makeHost),
)
export function persist() {
  localStorage.setItem(
    storage,
    JSON.stringify(
      hosts.value.map(
        ({
          id,
          name,
          origin,
          local,
          os,
          policy,
          user,
          port,
          shared,
          workspaceLabel,
          manual,
          revoked,
          writeScope,
          draftPrefix,
        }) => ({
          id,
          name,
          origin,
          local,
          os,
          policy,
          user,
          port,
          shared,
          workspaceLabel,
          manual,
          revoked,
          writeScope,
          draftPrefix,
        }),
      ),
    ),
  )
}
export class CoreError extends Error {
  constructor(
    public status: number,
    message: string,
    public code?: string,
  ) {
    super(message)
  }
}
export const beforeQuarantine = new Set<(h: Host) => void>()
export async function api<T>(h: Host, path: string, body?: unknown): Promise<T> {
  if (h.revoked) throw new CoreError(401, '授权已失效，请重新配对')
  const policy = h.policy
  const res = await invoke<{ status: number; route: string; data: T }>('request', {
    id: h.id,
    policy,
    path,
    body: body ?? null,
  })
  if (res.status === 401 && !h.revoked) {
    if (h.shared) for (const flush of beforeQuarantine) flush(h)
    h.revoked = true
    h.sessions = []
    h.firstDrafts = []
    h.projects = []
    h.unavailableAgents = undefined
    h.info = {}
    h.route = ''
    h.error = h.shared ? '授权失效，等待同步' : '授权已失效，请移除后重新配对'
    persist()
    closeShell(h.id)
    for (const key of Object.keys(indicators)) if (key.startsWith(h.id + '/')) delete indicators[key]
    // A member can normally renew its ticket. Keep the encrypted records
    // isolated until claim proves continuity or removeHost discards them.
    if (!h.shared) void purge(h.id).catch(notify)
  }
  if (h.revoked) throw new CoreError(401, h.error)
  if (policy !== h.policy && body === undefined) throw Error('通讯方式已改变，请重新同步')
  if (policy === h.policy) h.route = res.route
  if (res.status >= 400)
    throw new CoreError(
      res.status,
      (res.data as { error?: string })?.error || '请求失败',
      (res.data as { code?: string })?.code,
    )
  return res.data
}
const fetching = new Map<string, Promise<Record<string, string>>>()
export function readHost(h: Host) {
  const key = h.id + '/' + h.policy
  let request = fetching.get(key)
  if (!request) {
    request = api<Record<string, string>>(h, 'host')
      .then((info) => {
        const scope = info.writeScope
        if (scope && scope !== h.writeScope) {
          if (h.writeScope || scope === 'read') {
            // A change in write authority starts a fresh draft namespace. A
            // later grant on the same ticket cannot expose earlier messages.
            h.draftPrefix = crypto.randomUUID() + '/'
            h.firstDrafts = []
            for (const tab of [...tabs.value]) if (tab.host === h) closeChat(tab.key)
            for (const name of ['Codex', 'Antigravity'])
              localStorage.removeItem('orbit.engine.' + h.id + '.' + name)
            for (const id of Object.keys(indicators)) if (id.startsWith(h.id + '/')) delete indicators[id]
          }
          h.writeScope = scope
          persist()
        }
        return info
      })
      .finally(() => fetching.delete(key))
    fetching.set(key, request)
  }
  return request
}
export async function refresh(h: Host) {
  if (h.loading || h.revoked) return
  h.loading = true
  h.error = ''
  let retry = false
  try {
    h.info = await readHost(h)
    if (h.info.os && h.os !== h.info.os) {
      h.os = h.info.os
      persist()
    }
    const { projects, sessions } = h
    const data = await api<Library>(h, 'conversations')
    // An older index must not undo a project or conversation change made in flight.
    if (h.projects !== projects || h.sessions !== sessions) {
      retry = true
      return
    }
    // A slow provider may still be refreshing. Keep only its missing rows,
    // never rows removed by a successful listing or explicitly hidden.
    const unavailable = new Set(data.unavailableAgents)
    const nextProjects = data.projects || []
    const nextSessions = data.sessions || []
    if (unavailable.size) {
      const seenProjects = new Set([...nextProjects, ...(data.removedProjects ?? [])].map((p) => p.id))
      const seenSessions = new Set(nextSessions.map((s) => s.id))
      for (const project of projects)
        if (unavailable.has(agent(project)) && !seenProjects.has(project.id)) nextProjects.push(project)
      for (const session of sessions) {
        const provider = session.id.startsWith('agy-') ? 'Antigravity' : 'Codex'
        if (unavailable.has(provider) && !seenSessions.has(session.id)) nextSessions.push(session)
      }
    }
    h.projects = nextProjects
    h.sessions = nextSessions
    h.unavailableAgents = data.unavailableAgents
    cacheLibrary(h)
    for (const t of tabs.value.filter((t) => t.host === h)) {
      const s = h.sessions.find((s) => s.id === t.session.id)
      if (s) Object.assign(t.session, s)
    }
  } catch (e) {
    h.error = e instanceof Error ? e.message : String(e)
    h.route = ''
  } finally {
    h.loading = false
    if (retry) void refresh(h)
  }
}
const allPlaces = computed<Place[]>(() =>
  hosts.value.flatMap((host) => host.projects.map((project) => ({ host, project }))),
)
export function tabFor({ host, project }: Place, session: Session): Tab {
  const firstId = host.firstDrafts.find(
    (d) => d.id === session.id && d.projectId === project.id && d.provider === agent(project),
  )?.localId
  return { host, project, session, firstId, draftPrefix: host.draftPrefix, key: host.id + '/' + session.id }
}
const firstIndex = (host: Host) => 'first-drafts/' + (host.draftPrefix || 'original')
export async function restoreFirstDrafts(host: Host) {
  const index = firstIndex(host)
  const rows = await load<FirstDraft[]>(host.id, index)
  if (!host.revoked && index === firstIndex(host) && rows) host.firstDrafts = rows
}
// Reserve a row independently from the server's catalog. No attachment bytes
// are duplicated, and subsequent keystrokes do not rewrite the directory.
export function indexFirstDraft(t: Tab, text: string) {
  const { host, session, project, firstId } = t
  if (
    !firstId ||
    host.revoked ||
    t.draftPrefix !== host.draftPrefix ||
    host.firstDrafts.some((d) => d.id === session.id)
  )
    return
  const row: FirstDraft = {
    id: session.id,
    projectId: project.id,
    localId: firstId,
    provider: agent(project),
    title: '草稿 · ' + (text.trim().slice(0, 44) || '新会话'),
    updatedAt: new Date().toISOString(),
  }
  host.firstDrafts.push(row)
  return save(host.id, firstIndex(host), host.firstDrafts).catch((error) => {
    host.firstDrafts = host.firstDrafts.filter((r) => r.id !== row.id)
    throw error
  })
}
export function unindexFirstDraft(t: Tab) {
  const { host, session } = t
  if (
    host.revoked ||
    t.draftPrefix !== host.draftPrefix ||
    !host.firstDrafts.some((d) => d.id === session.id)
  )
    return
  host.firstDrafts = host.firstDrafts.filter((d) => d.id !== session.id)
  return save(host.id, firstIndex(host), host.firstDrafts)
}
export const tabs = ref<Tab[]>([])
export const conversations = computed(() => {
  // Local rows stay outside the cached index and survive a concurrent refresh.
  const rows = tabs.value.filter((t) => !t.session.id)
  for (const host of hosts.value) {
    const lookup = new Map(host.projects.map((p) => [p.id, p]))
    for (const session of host.sessions) {
      const project = lookup.get(session.projectId)
      if (project) rows.push(tabFor({ host, project }, session))
    }
    const listed = new Set(host.sessions.map((s) => s.id))
    for (const row of host.firstDrafts) {
      const project = lookup.get(row.projectId)
      if (!listed.has(row.id) && project && agent(project) === row.provider)
        rows.push(tabFor({ host, project }, { ...row }))
    }
  }
  return rows.sort((a, b) => (Date.parse(b.session.updatedAt) || 0) - (Date.parse(a.session.updatedAt) || 0))
})
export const selection = ref('')
export const active = computed(() => tabs.value.find((t) => t.key === selection.value))
export function openChat(t: Tab) {
  if (t.host.revoked || t.host.draftPrefix !== t.draftPrefix) return
  if (!tabs.value.some((item) => item.key === t.key)) tabs.value.push(t)
  // Reopening the active chat after browsing another project won't trigger the active watcher.
  if (selection.value === t.key) visit(t)
  selection.value = t.key
}
export function closeChat(key: string) {
  const i = tabs.value.findIndex((t) => t.key === key)
  if (i < 0) return
  tabs.value.splice(i, 1)
  if (selection.value === key) selection.value = tabs.value[Math.min(i, tabs.value.length - 1)]?.key || ''
}

// A quick reopen must not send with the lease the old editor is about to release.
const closingChats = new Map<string, Promise<void>>()
export function closingChat(key: string) {
  return closingChats.get(key)
}
export async function finishClosingChats() {
  if (closingChats.size) await Promise.race([Promise.all(closingChats.values()), wait(1500)])
}
export function releaseClosedChat(host: Host, id: string, pendingLease?: () => Promise<string | undefined>) {
  const key = host.id + '/' + id
  if (!id || host.revoked || closingChats.has(key)) return
  const path = 'sessions/' + id + '/'
  async function release() {
    let lease = await pendingLease?.()
    if (host.revoked) return
    if (!lease) {
      // Creation returns only the session ID. Read our lease without requesting a new one.
      lease =
        host.info.writerStatus === '1'
          ? (await api<{ lease?: string }>(host, path + 'writer')).lease
          : (await api<{ writer: { lease?: string } }>(host, path + 'updates', { cursor: '' })).writer.lease
    }
    if (lease) {
      const whenIdle = host.info.releaseWhenIdle === '1' ? true : undefined
      await api(host, path + 'release', { lease, whenIdle })
    }
  }
  const job = release()
    .catch(() => {
      // An offline or older Core will expire the idle writer itself.
    })
    .finally(() => closingChats.delete(key))
  closingChats.set(key, job)
}
const creations = new Map<string, string>()
export function newChat({ host, project }: Place) {
  const key = host.id + '/new/' + project.id
  const pending = tabs.value.find((t) => t.key === key)
  if (pending) {
    openChat(pending)
    if (pending.creation?.error) void createSession(pending)
    return
  }
  const editorId = crypto.randomUUID()
  const tab = reactive<Tab>({
    host,
    project,
    draftPrefix: host.draftPrefix,
    key,
    session: { id: '', projectId: project.id, title: '新会话', updatedAt: new Date().toISOString() },
    firstId: editorId,
    creation: { editorId, error: '' },
  })
  openChat(tab)
  void createSession(tab)
}
async function createSession(tab: Tab) {
  const { host, project, key, creation } = tab
  if (!creation || tab.session.id) return
  creation.error = ''
  await nextTick()
  if (!tabs.value.includes(tab) || host.revoked) return
  const requestId = creations.get(key) || crypto.randomUUID()
  creations.set(key, requestId)
  let session: Session
  try {
    const { model, reasoning_effort } = defaults(tab)
    session = await api<Session>(host, 'projects/' + project.id + '/sessions', {
      requestId,
      ...(host.info.sessionDefaults === '1' ? { model, reasoning_effort } : {}),
    })
    if (!session.id || session.projectId !== project.id) throw Error('电脑返回的会话信息无效')
  } catch (e) {
    creation.error = (e instanceof Error ? e.message : String(e)) || '请重试'
    return
  }
  if (creations.get(key) === requestId) creations.delete(key)
  if (!hosts.value.includes(host)) return
  const open = tabs.value.includes(tab)
  if (!open && !tabs.value.some((t) => t.key === key || t.key === host.id + '/' + session.id))
    releaseClosedChat(host, session.id)
  if (!open && !host.projects.some((p) => p.id === project.id)) return
  if (!host.sessions.some((s) => s.id === session.id)) host.sessions = [session, ...host.sessions]
  if (open) {
    const realKey = host.id + '/' + session.id
    // After a lost response the user may have opened the session from a refreshed index.
    if (tabs.value.some((t) => t.key === realKey) || visits.chats.includes(realKey)) {
      creation.error = '该对话已单独打开。重试会为当前草稿新建另一条对话。'
      return
    }
    Object.assign(tab.session, session)
    tab.key = realKey
    if (selection.value === key) selection.value = realKey
    // Keep the visit order even if another chat is now active.
    const index = visits.chats.indexOf(key)
    if (index >= 0) {
      visits.chats[index] = realKey
      persistVisits()
    }
  }
  cacheLibrary(host)
}
export function relative(date: string) {
  const minutes = (Date.now() - Date.parse(date)) / 60000
  if (!Number.isFinite(minutes)) return ''
  if (minutes < 1) return '刚刚'
  if (minutes < 60) return Math.floor(minutes) + ' 分钟'
  if (minutes < 1440) return Math.floor(minutes / 60) + ' 小时'
  return new Date(date).toLocaleDateString('zh-CN', { month: 'numeric', day: 'numeric' })
}
export const panel = ref<'diff' | 'replyDiff' | 'preview' | 'shell' | ''>('')
export const shellTabs = ref<{ id: string; name: string; remote?: Device; cwd?: string }[]>([])
export const shellId = ref('')
export function openShell(host?: Host) {
  const project = !host && active.value?.host.local ? active.value.project : undefined
  const cwd = project?.path
  const id = host?.id ?? (cwd ? `local:${cwd}` : 'local')
  if (!shellTabs.value.some((t) => t.id === id)) {
    const remote = host
      ? {
          id: host.id,
          os: host.os,
          get name() {
            return host.name
          },
          origin: host.origin,
          local: false,
          user: host.user,
          port: host.port,
          policy: host.policy,
        }
      : undefined
    shellTabs.value.push({
      id,
      cwd,
      get name() {
        if (remote) return remote.name + ' · SSH'
        return project ? '本地终端 · ' + folder(project) : '本地终端'
      },
      remote,
    })
  }
  shellId.value = id
  panel.value = 'shell'
}
export function closeShell(id: string) {
  shellTabs.value = shellTabs.value.filter((t) => t.id !== id)
  if (shellId.value === id) shellId.value = shellTabs.value.at(-1)?.id || ''
  if (!shellId.value && panel.value === 'shell') panel.value = ''
}
export const artifacts = reactive(new Map<string, { diff: string; html: string }>())

export function defaults(p: Place): Record<string, string> {
  return JSON.parse(localStorage.getItem('orbit.engine.' + p.host.id + '.' + agent(p.project)) || '{}')
}
export function rememberSettings(p: Place, values: Record<string, string>) {
  if (!p.host.revoked)
    localStorage.setItem(
      'orbit.engine.' + p.host.id + '.' + agent(p.project),
      JSON.stringify({ ...defaults(p), ...values }),
    )
}
export function cacheLibrary(h: Host) {
  if (!h.revoked)
    void save(h.id, 'index', { projects: h.projects, sessions: h.sessions, agent: h.info.agent }).catch(
      notify,
    )
}
export async function restoreLibrary() {
  await Promise.all(
    hosts.value
      .filter((h) => !h.revoked)
      .map(async (h) => {
        await restoreFirstDrafts(h).catch(notify)
        const library = await load<Library & { agent: string }>(h.id, 'index').catch(notify)
        if (library && !h.route && !h.revoked) {
          h.projects = library.projects
          h.sessions = library.sessions
          h.info = { agent: library.agent }
        }
      }),
  )
}
export async function removeHost(h: Host) {
  await invoke('forget', { id: h.id })
  h.revoked = true
  for (const t of [...tabs.value]) if (t.host.id === h.id) closeChat(t.key)
  closeShell(h.id)
  hosts.value = hosts.value.filter((v) => v.id !== h.id)
  visits.pins = visits.pins.filter((key) => !key.startsWith(h.id + '/'))
  persistVisits()
  persist()
  for (const a of ['Codex', 'Antigravity']) localStorage.removeItem('orbit.engine.' + h.id + '.' + a)
  for (const k of Object.keys(indicators)) if (k.startsWith(h.id + '/')) delete indicators[k]
  await purge(h.id)
}
export const indicators = reactive<Record<string, 'busy' | 'unread' | 'pending'>>(
  JSON.parse(localStorage.orbitIndicators || '{}'),
)
export const supportsArchive = (t: Tab) =>
  !!t.session.id && !t.firstId && agent(t.project) === 'Codex' && t.host.info.archiveCodexSession === '1'
export function archiveBlockReason(t: Tab) {
  if (indicators[t.key] === 'busy') return '对话正在进行，请在完成后归档。'
  if (indicators[t.key] === 'pending') return '请先打开对话，确认待发送消息的状态。'
  return ''
}
watch(indicators, (v) => (localStorage.orbitIndicators = JSON.stringify(v)))
const visits = reactive<{ projects: string[]; chats: string[]; pins: string[] }>({
  projects: [],
  chats: [],
  pins: [],
  ...JSON.parse(localStorage.orbitVisits || '{}'),
})
function bump(list: string[], id: string) {
  const i = list.indexOf(id)
  if (i >= 0) list.splice(i, 1)
  list.unshift(id)
  list.splice(128)
}
const placeKey = (p: Place) => [p.host.id, agent(p.project), p.project.id].join('/')
function persistVisits() {
  const chats = visits.chats.filter((key) => !key.includes('/new/'))
  localStorage.orbitVisits = JSON.stringify({ projects: visits.projects, chats, pins: visits.pins })
}
export const isPinned = (t: Tab) => visits.pins.includes(t.key)
export function setPinned(t: Tab, pinned: boolean) {
  if (!t.session.id || isPinned(t) === pinned) return
  if (pinned) visits.pins.unshift(t.key)
  else visits.pins = visits.pins.filter((key) => key !== t.key)
  persistVisits()
}
export function visit(p: Place) {
  bump(visits.projects, placeKey(p))
  persistVisits()
}
function read() {
  if (document.hasFocus() && indicators[selection.value] === 'unread') delete indicators[selection.value]
}
window.addEventListener('focus', read)
watch(active, (t) => {
  if (!t) return
  bump(visits.chats, t.key)
  visit(t)
  read()
})
function inVisitOrder<T>(list: string[], source: T[], key: (t: T) => string) {
  const remaining = new Map(source.map((t) => [key(t), t]))
  const result: T[] = []
  for (const id of list) {
    const item = remaining.get(id)
    if (item !== undefined) {
      result.push(item)
      remaining.delete(id)
    }
  }
  return { visited: result, remaining }
}
export const projectVisitOrder = () => visits.projects.slice()
export function orderedProjects(order: string[]) {
  const { visited, remaining } = inVisitOrder(order, allPlaces.value, placeKey)
  return [...visited, ...remaining.values()]
}
export const places = computed(() => orderedProjects(visits.projects))
const chatOrder = computed(() => inVisitOrder(visits.chats, conversations.value, (t) => t.key))
export const orderedChats = computed(() => [
  ...chatOrder.value.visited,
  ...chatOrder.value.remaining.values(),
])
export const quickResume = computed(() => {
  const chats = orderedChats.value
  if (!visits.pins.length) return chats.slice(0, 3)
  const { visited: pinned, remaining } = inVisitOrder(visits.pins, chats, (t) => t.key)
  return [...pinned, ...Array.from(remaining.values()).slice(0, 3)]
})
