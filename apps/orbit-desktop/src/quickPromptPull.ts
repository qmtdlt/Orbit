import { computed, watch } from 'vue'
import { confirmed, hostFor, localKey, paused, promptRequests, roster } from './space'
import { clientKind, deviceLabels } from './deviceKind'
import { api, CoreError, wait, type Host } from './workspace'
import { promptList } from './promptList'
import type { Prompt } from './preferences'

const path = 'workspace/quick-prompts'
interface Result {
  state: 'pending' | 'ready' | 'rejected' | 'cancelled'
  items?: unknown
}

export const promptPeers = computed(() => {
  const r = roster.value
  if (!r || !(r.root === localKey.value || r.clients.some((m) => m.key === localKey.value))) return []
  return [{ key: r.root, name: '管理端', deviceKind: r.ownerDeviceKind }, ...r.clients]
    .filter((m) => m.key !== localKey.value)
    .map((m) => {
      const kind = deviceLabels[clientKind(m.deviceKind, m.name)]
      const name = m.name.includes(kind) ? m.name : m.name + ' · ' + kind
      return { key: m.key, name: name + ' · ' + m.key.slice(0, 6) }
    })
})

export function currentPeer(root: string, key: string, peer: string) {
  if (roster.value?.root === root && localKey.value === key)
    return promptPeers.value.find((m) => m.key === peer)
}

function routes(peer: string) {
  const r = roster.value!
  const local = r.clients.find((m) => m.key === localKey.value)
  const recipient = r.clients.find((m) => m.key === peer)
  return r.hosts.flatMap((c) => {
    const h = hostFor(c)
    if (
      c.removed ||
      paused(c.id) ||
      !h?.route ||
      h.info.workspaceHost !== c.id ||
      h.info.quickPromptPull !== '1' ||
      confirmed[c.id] !== r.revision ||
      local?.access?.[c.id] === 'deny' ||
      recipient?.access?.[c.id] === 'deny'
    )
      return []
    return [h]
  })
}

// All participating Cores see the same request. Stop waiting as soon as any
// of them delivers the source's answer, even if another route is offline.
export async function pullPrompts(root: string, key: string, peer: string, signal: AbortSignal) {
  const valid = () => !!currentPeer(root, key, peer)
  if (!valid() || signal.aborted) throw Error('工作空间已变化，请重新选择设备')
  const hosts = routes(peer)
  if (!hosts.length) throw Error('请确认两端已连接同一台支持拉取的 Orbit Core，并在「设备与授权」同步')
  const id = crypto.randomUUID()
  let done = false
  const deadline = Date.now() + 90000
  const cancel = (h: Host) => void api(h, path, { action: 'cancel', id, root }).catch(() => {})
  async function request(h: Host) {
    let response = await api<Result>(h, path, { action: 'request', id, root, peer })
    if (done) cancel(h) // A slow request may reach Core after the initial cancellation.
    while (!done && valid() && Date.now() < deadline && routes(peer).includes(h)) {
      if (response.state === 'ready' || response.state === 'rejected') return response
      if (response.state !== 'pending') throw Error('拉取请求已失效')
      await wait(2000)
      if (done || !valid() || !routes(peer).includes(h)) break
      try {
        response = await api<Result>(h, path, { action: 'poll', id, root })
      } catch (e) {
        if (e instanceof CoreError) throw e
        // Retry a transient lost poll with the original ID.
      }
    }
    throw Error('连接已变化或拉取已超时，请重试')
  }
  let stop!: (error: Error) => void
  const stopped = new Promise<never>((_, reject) => {
    stop = reject
  })
  const abort = () => stop(Error('已取消拉取'))
  const timeout = window.setTimeout(() => stop(Error('拉取超时，请在来源设备打开 Orbit 后重试')), 90000)
  const unwatch = watch(valid, (ok) => {
    if (!ok) stop(Error('工作空间已变化，请重新选择设备'))
  })
  signal.addEventListener('abort', abort)
  try {
    const result = await Promise.race([Promise.any(hosts.map(request)), stopped])
    if (result.state === 'rejected') throw Error('来源设备已拒绝本次拉取')
    const items = promptList(result.items)
    if (!items.length) throw Error('来源设备没有快捷提示词，已保留本机列表')
    return items.map((item) => ({ ...item, id: crypto.randomUUID() }))
  } catch (e) {
    if (e instanceof AggregateError) throw e.errors[0] || Error('没有可用的工作空间连接')
    throw e
  } finally {
    done = true
    unwatch()
    signal.removeEventListener('abort', abort)
    clearTimeout(timeout)
    hosts.forEach(cancel)
  }
}

interface Incoming {
  token: string
  peer: string
  name: string
  id: string
  root: string
  hosts: Host[]
}
export const incomingPulls = computed(() => {
  const requests = new Map<string, Incoming>()
  for (const [hostID, q] of Object.entries(promptRequests)) {
    const member = currentPeer(q.root, localKey.value, q.peer)
    if (!member || !q.id) continue
    const h = routes(q.peer).find((host) => host.info.workspaceHost === hostID)
    if (!h) continue
    const token = [q.root, localKey.value, q.peer, q.id].join(':')
    const previous = requests.get(token)
    if (previous) previous.hosts.push(h)
    else requests.set(token, { ...q, token, name: member.name, hosts: [h] })
  }
  return requests
})

export async function answerPull(token: string, prompts?: Prompt[]): Promise<void> {
  const q = incomingPulls.value.get(token)
  if (!q) throw Error('拉取请求已失效')
  let items: ReturnType<typeof promptList> | undefined
  if (prompts) {
    try {
      items = promptList(prompts)
    } catch (e) {
      // Refuse an invalid list instead of leaving the requester waiting.
      void answerPull(token).catch(() => {})
      throw e
    }
  }
  const data = items ? { action: 'reply', items } : { action: 'reject' }
  const { root, id, peer } = q
  // Only one route needs the list. Fall back to a second confirmed request on error.
  for (const h of q.hosts) {
    if (!incomingPulls.value.get(token)?.hosts.includes(h)) continue
    try {
      await api(h, path, { root, id, peer, ...data })
      return
    } catch {
      // The requesting device might have cancelled this route.
    }
  }
  throw Error('请求已失效或无法连接，请让对方重新拉取')
}
