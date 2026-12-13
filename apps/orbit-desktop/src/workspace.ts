import { load, save, purge } from './store'
import { computed, reactive, ref, watch } from 'vue'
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
interface Library {
  projects: Project[]
  sessions: Session[]
  unavailableAgents?: Agent[]
}
export interface Host extends Device, Library {
  info: Record<string, string>
  route: string
  error: string
  loading: boolean
  revoked: boolean
}
export interface Place {
  host: Host
  project: Project
}
export interface Tab extends Place {
  key: string
  session: Session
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
        ({ id, name, origin, local, os, policy, user, port, shared, workspaceLabel, manual, revoked }) => ({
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
export async function api<T>(h: Host, path: string, body?: unknown): Promise<T> {
  if (h.revoked) throw new CoreError(401, '授权已失效，请重新配对')
  const policy = h.policy
  const res = await invoke<{ status: number; route: string; data: T }>('request', {
    id: h.id,
    policy,
    path,
    body: body ?? null,
  })
  if (res.status === 401) {
    h.revoked = true
    h.sessions = []
    h.projects = []
    h.unavailableAgents = undefined
    h.info = {}
    h.route = ''
    h.error = h.shared ? '授权失效，等待同步' : '授权已失效，请移除后重新配对'
    persist()
    closeShell(h.id)
    for (const key of Object.keys(indicators)) if (key.startsWith(h.id + '/')) delete indicators[key]
    void purge(h.id).catch(notify)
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
    request = api<Record<string, string>>(h, 'host').finally(() => fetching.delete(key))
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
    h.projects = data.projects || []
    h.sessions = data.sessions || []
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
export const places = computed<Place[]>(() =>
  hosts.value.flatMap((host) => host.projects.map((project) => ({ host, project }))),
)
export function tabFor({ host, project }: Place, session: Session): Tab {
  return { host, project, session, key: host.id + '/' + session.id }
}
export const conversations = computed(() => {
  const rows: Tab[] = []
  for (const host of hosts.value) {
    const lookup = new Map(host.projects.map((p) => [p.id, p]))
    for (const session of host.sessions) {
      const project = lookup.get(session.projectId)
      if (project) rows.push(tabFor({ host, project }, session))
    }
  }
  return rows.sort((a, b) => (Date.parse(b.session.updatedAt) || 0) - (Date.parse(a.session.updatedAt) || 0))
})
export const tabs = ref<Tab[]>([])
export const selection = ref('')
export const active = computed(() => tabs.value.find((t) => t.key === selection.value))
export function openChat(t: Tab) {
  if (!tabs.value.some((item) => item.key === t.key)) tabs.value.push(t)
  selection.value = t.key
}
export function closeChat(key: string) {
  const i = tabs.value.findIndex((t) => t.key === key)
  if (i < 0) return
  tabs.value.splice(i, 1)
  if (selection.value === key) selection.value = tabs.value[Math.min(i, tabs.value.length - 1)]?.key || ''
}
const creations = new Map<string, string>()
export async function newChat(place: Place) {
  const { host, project } = place
  const key = host.id + '/' + project.id
  const requestId = creations.get(key) || crypto.randomUUID()
  creations.set(key, requestId)
  const { model, reasoning_effort } = defaults(place)
  const session = await api<Session>(host, 'projects/' + project.id + '/sessions', {
    requestId,
    ...(host.info.sessionDefaults === '1' ? { model, reasoning_effort } : {}),
  })
  creations.delete(key)
  if (!hosts.value.includes(host)) return
  if (!host.sessions.some((s) => s.id === session.id)) host.sessions = [session, ...host.sessions]
  cacheLibrary(host)
  openChat(tabFor(place, session))
}
export function relative(date: string) {
  const minutes = (Date.now() - Date.parse(date)) / 60000
  if (!Number.isFinite(minutes)) return ''
  if (minutes < 1) return '刚刚'
  if (minutes < 60) return Math.floor(minutes) + ' 分钟'
  if (minutes < 1440) return Math.floor(minutes / 60) + ' 小时'
  return new Date(date).toLocaleDateString('zh-CN', { month: 'numeric', day: 'numeric' })
}
export const panel = ref<'diff' | 'preview' | 'shell' | ''>('')
export const shellTabs = ref<{ id: string; name: string; remote?: Device }[]>([])
export const shellId = ref('')
export function openShell(host?: Host) {
  const id = host?.id || 'local'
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
      get name() {
        return remote ? remote.name + ' · SSH' : '本地终端'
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
  persist()
  for (const a of ['Codex', 'Antigravity']) localStorage.removeItem('orbit.engine.' + h.id + '.' + a)
  for (const k of Object.keys(indicators)) if (k.startsWith(h.id + '/')) delete indicators[k]
  await purge(h.id)
}
export const indicators = reactive<Record<string, 'busy' | 'unread' | 'pending'>>(
  JSON.parse(localStorage.orbitIndicators || '{}'),
)
watch(indicators, (v) => (localStorage.orbitIndicators = JSON.stringify(v)))
const visits = reactive<{ projects: string[]; chats: string[] }>(
  JSON.parse(localStorage.orbitVisits || '{"projects":[],"chats":[]}'),
)
function bump(list: string[], id: string) {
  const i = list.indexOf(id)
  if (i >= 0) list.splice(i, 1)
  list.unshift(id)
  list.splice(128)
}
const placeKey = (p: Place) => [p.host.id, agent(p.project), p.project.id].join('/')
export function visit(p: Place) {
  bump(visits.projects, placeKey(p))
  localStorage.orbitVisits = JSON.stringify(visits)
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
function recent<T>(list: string[], source: T[], key: (t: T) => string, n: number) {
  const lookup = new Map(source.map((t) => [key(t), t]))
  return list.flatMap((id) => (lookup.has(id) ? [lookup.get(id)!] : [])).slice(0, n)
}
export const recentProjects = computed(() => recent(visits.projects, places.value, placeKey, 3))
export const recentChats = computed(() => recent(visits.chats, conversations.value, (t) => t.key, 5))
