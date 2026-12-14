import { computed, ref, reactive, shallowRef } from 'vue'
import { invoke } from '@tauri-apps/api/core'
import {
  hosts,
  readHost,
  api,
  makeHost,
  persist,
  refresh,
  restoreFirstDrafts,
  removeHost,
  notify,
  CoreError,
  wait,
  type Host,
} from './workspace'
import { load, save } from './store'
import { knownDeviceKind, localKind } from './deviceKind'
import * as crypto from './roster'
import type { Roster, Envelope, Computer, Member, Offer, Join } from './roster'

interface HostOrder {
  version: number
  hosts: string[]
  pending?: boolean
}
interface Identity {
  secret: string
  envelope: Envelope
  paused: string[]
  used: Record<string, number>
  order?: HostOrder
}
interface Result {
  envelope: Envelope
  quickPromptRequest?: { id: string; peer: string }
  computerName?: { host: string; version: number; nickname: string }
  hostOrder?: { version: number; hosts: string[] }
  sentName?: string
  sentOrder?: number
  pending?: boolean
  bound?: boolean
  renewedFrom?: string
  renewalId?: string
  id?: string
  local?: boolean
}
export interface Access {
  id: string
  name: string
  prompt: boolean
  workspace: boolean
  current: boolean
  protected: boolean
  canAllow: boolean
  memberKey?: string
  limit?: string
}
export const roster = shallowRef<Roster>()
export const localKey = ref('')
export const promptRequests = reactive<Record<string, { root: string; id: string; peer: string }>>({})
export const owner = computed(() => !!roster.value && roster.value.root === localKey.value)
export const statuses = reactive<Record<string, string>>({})
export const confirmed = reactive<Record<string, number>>({})
export const limits = reactive<Record<string, Access[]>>({})
export const syncing = ref(false),
  spaceError = ref(''),
  inviting = ref(false)
const identity = shallowRef<Identity>()
// Keep private workspace material out of components and persisted clipboard preferences.
export function configureClipboard(targets: Record<string, unknown>) {
  const current = identity.value
  const setup =
    current && Object.keys(targets).length
      ? { identity: { secret: current.secret, envelope: current.envelope }, targets }
      : null
  return invoke<void>('clip_configure', { setup })
}
let serial = Promise.resolve()
function exclusive<T>(job: () => Promise<T>) {
  const next = serial.then(job)
  serial = next.then(
    () => {},
    () => {},
  )
  return next
}
function workspaceHostId(h: Host, r?: Roster) {
  if (!r) return undefined
  const direct = h.shared || h.info.workspaceHost
  if (direct && r.hosts.some((c) => c.id === direct && c.origin === h.origin && !c.removed)) return direct
  return r.hosts.find((c) => c.origin === h.origin && !c.removed)?.id
}
function effectiveOrderIds(r?: Roster, order?: HostOrder) {
  if (!r) return []
  const active = r.hosts.filter((c) => !c.removed)
  const activeSet = new Set(active.map((c) => c.id))
  const ids: string[] = []
  const seen = new Set<string>()
  if (order && order.version > 0) {
    for (const id of order.hosts) {
      if (activeSet.has(id) && !seen.has(id)) {
        seen.add(id)
        ids.push(id)
      }
    }
  }
  for (const c of active) {
    if (!seen.has(c.id)) {
      seen.add(c.id)
      ids.push(c.id)
    }
  }
  return ids
}
function applyHostOrder(r?: Roster, order?: HostOrder) {
  if (!r || hosts.value.length < 2) return
  const ids = effectiveOrderIds(r, order)
  if (!ids.length) return
  const rank = new Map(ids.map((id, i) => [id, i]))
  const indexed = hosts.value.map((h, i) => {
    const wsId = workspaceHostId(h, r)
    return { h, i, rank: wsId !== undefined ? (rank.get(wsId) ?? Infinity) : Infinity }
  })
  indexed.sort((a, b) => (a.rank !== b.rank ? a.rank - b.rank : a.i - b.i))
  const next = indexed.map((item) => item.h)
  if (next.some((h, i) => h !== hosts.value[i])) {
    hosts.value = next
    persist()
  }
}
async function install(next: Identity, restore = false) {
  const r = crypto.verify(next.envelope, roster.value?.root)
  const key = crypto.publicKey(next.secret)
  if (!restore) await save('account', 'identity', next)
  identity.value = next
  localKey.value = key
  roster.value = r
  applyHostOrder(r, next.order)
}
const ready = load<Identity>('account', 'identity')
  .then((i) => i && install(i, true))
  .catch((e) => {
    spaceError.value = String(e)
  })
function requireReady() {
  if (spaceError.value) throw Error(spaceError.value)
}
async function create() {
  const secret = crypto.random()
  await install({
    secret,
    envelope: crypto.signed({ root: crypto.publicKey(secret), revision: 1, hosts: [], clients: [] }, secret),
    paused: [],
    used: {},
  })
}
async function edit(fn: (r: Roster) => void, join?: Join, order?: HostOrder) {
  if (!owner.value || !identity.value || !roster.value) throw Error('需要管理端权限')
  const next = structuredClone(identity.value)
  if (join) {
    crypto.validateJoin(join)
    next.used = Object.fromEntries(Object.entries(next.used).filter(([, expiry]) => expiry > crypto.now()))
    if (next.used[join.key]) throw Error('此申请已处理')
    next.used[join.key] = join.expires
  }
  if (order) next.order = order
  const r = structuredClone(roster.value)
  fn(r)
  r.revision++
  next.envelope = crypto.signed(r, next.secret)
  await install(next)
  return next.envelope
}
export const hostFor = (c: Computer) => hosts.value.find((h) => h.origin === c.origin && !h.revoked)
export const paused = (id: string) => identity.value?.paused.includes(id)
const rosterTitle = (c: Computer) => c.nickname || c.name || c.origin
export function title(c: Computer) {
  const h = hostFor(c)
  return h?.workspaceLabel?.host === c.id ? h.name : rosterTitle(c)
}
export function changeMember(key: string, change?: Partial<Pick<Member, 'prompt' | 'access'>>) {
  return exclusive(async () => {
    await edit((r) => {
      const i = r.clients.findIndex((m) => m.key === key)
      if (i < 0) throw Error('此设备已被移除')
      if (change) Object.assign(r.clients[i], change)
      else r.clients.splice(i, 1)
    })
    await synchronize()
  })
}
export function share(id: string, enabled: boolean) {
  return exclusive(async () => {
    await edit((r) => {
      r.hosts.find((c) => c.id === id)!.removed = !enabled
    })
    await synchronize()
  })
}
export function pause(id: string, value: boolean) {
  return exclusive(async () => {
    const i = identity.value!
    await install({
      ...i,
      paused: value ? [...new Set([...i.paused, id])] : i.paused.filter((k) => k !== id),
    })
    if (!value) await synchronize()
  })
}
export function leave() {
  return exclusive(async () => {
    if (inviting.value) throw Error('请先结束邀请')
    for (const h of hosts.value.filter((h) => h.shared)) await removeHost(h)
    await save('account', 'identity', undefined)
    identity.value = undefined
    localKey.value = ''
    roster.value = undefined
    for (const id of Object.keys(promptRequests)) delete promptRequests[id]
    syncDisplayNames()
    for (const dict of [statuses, confirmed, limits]) for (const id of Object.keys(dict)) delete dict[id]
  })
}
function profile(h: Host, old?: Computer): Computer {
  const i = h.info
  const label = h.workspaceLabel?.host === i.workspaceHost ? h.workspaceLabel : undefined
  // Mirror only acknowledged names into the next owner snapshot. Never submit
  // a cached device card as a new rename.
  const nickname = label?.nickname ?? (old ? old.nickname : h.name)
  return {
    id: i.workspaceHost,
    origin: h.origin,
    name: i.name || h.name,
    nickname: nickname || undefined,
    os: i.os || h.os,
    policy: h.policy,
    removed: false,
    lan:
      i.lanKey && i.lanPort
        ? {
            key: i.lanKey,
            port: Number(i.lanPort),
            addresses: (i.lanAddresses || '').split(',').filter(Boolean).slice(0, 8),
          }
        : undefined,
    ssh: h.user ? { username: h.user, port: h.port } : undefined,
  }
}
function exchange<T>(c: Computer | Offer, action: string, body: object) {
  return invoke<T>('exchange', { origin: c.origin, lan: c.lan, policy: c.policy, action, body })
}
async function claim(c: Computer, state: Identity) {
  const key = localKey.value
  const previous = hosts.value.find((d) => d.revoked && d.shared === c.id && d.origin === c.origin)
  const target = previous ? { ...c, policy: previous.policy } : c
  if (previous?.manual && c.lan) target.lan = { ...c.lan, addresses: [previous.manual, ...c.lan.addresses] }
  const challenge = await exchange<{ host: string; nonce: string; renewal?: string }>(target, 'claim', {
    key,
  })
  if (!challenge.nonce || challenge.host !== c.id) throw Error('电脑身份已改变，请在管理端核对')
  const proof = crypto.sign(
    state.secret,
    ['orbit-claim-v1', c.id, roster.value!.root, challenge.nonce].join(':'),
  )
  const previousBinding =
    previous && challenge.renewal === '1' ? await invoke<string>('binding', { id: previous.id }) : undefined
  const result = await exchange<Result>(target, 'claim', {
    key,
    nonce: challenge.nonce,
    proof,
    envelope: state.envelope,
    previousBinding,
  })
  if (previousBinding && result.renewedFrom === previousBinding) result.renewalId = previous!.id
  return result
}
async function talk(c: Computer, enroll: boolean): Promise<Result> {
  const state = identity.value!,
    r = roster.value!
  const h = hostFor(c)
  if (!h) {
    if (owner.value) throw Error('等待管理端连接电脑')
    return claim(c, state)
  }
  if (!h.route && h.error) throw Error(h.error)
  if (h.info.workspaceHost !== c.id || (h.shared && h.shared !== c.id))
    throw Error(h.error || '请核对电脑身份和 Core 版本')
  const label = h.workspaceLabel
  const sentName =
    !c.removed && label?.host === c.id && h.info.workspaceNames === '1' ? label.pending : undefined
  const localOrder = state.order
  const canOrder = !c.removed && h.info.workspaceOrder === '1' && !!localOrder && localOrder.version > 0
  if (sentName === undefined && !enroll && confirmed[c.id] === r.revision && (owner.value || h.shared)) {
    const remote = await api<{
      root: string
      revision: number
      computerName?: Result['computerName']
      hostOrder?: Result['hostOrder']
      quickPromptRequest?: Result['quickPromptRequest']
    }>(h, 'workspace')
    const needsOrderPush = canOrder && localOrder.version > (remote.hostOrder?.version ?? 0)
    if (remote.root === r.root && remote.revision === r.revision && !needsOrderPush)
      return {
        envelope: state.envelope,
        computerName: remote.computerName,
        hostOrder: remote.hostOrder,
        quickPromptRequest: remote.quickPromptRequest,
      }
  }
  const fields: Record<string, unknown> = { envelope: state.envelope }
  if (sentName !== undefined) fields.rename = { host: c.id, version: label?.version ?? 0, nickname: sentName }
  let sentOrder: number | undefined
  if (canOrder) {
    sentOrder = localOrder.version
    fields.order = { version: localOrder.version, hosts: localOrder.hosts }
  }
  const bind = owner.value && !c.removed && (enroll || h.info.workspaceEnroll === '1')
  if (bind || (!owner.value && !h.shared)) {
    const digest = await invoke<string>('binding', { id: h.id })
    const adopt = !owner.value && h.info.unifiedAccess === '1' && !h.info.manageAccess
    const text = adopt ? ['orbit-adopt-v1', c.id, r.root, digest] : ['orbit-rebind-v1', c.id, digest]
    const proof = crypto.sign(state.secret, text.join(':'))
    Object.assign(
      fields,
      bind ? { enroll: true, ownerProof: proof } : { memberProof: proof, memberKey: localKey.value, adopt },
    )
  }
  return { ...(await api<Result>(h, 'workspace', fields)), sentName, sentOrder }
}
function permitted(r: Roster, c: Computer) {
  return !c.removed && r.clients.some((m) => m.key === localKey.value && m.access?.[c.id] !== 'deny')
}

export function renameHost(h: Host, nickname: string) {
  const c = roster.value?.hosts.find(
    (c) => c.id === (h.shared || h.info.workspaceHost) && c.origin === h.origin && !c.removed,
  )
  if (!h.workspaceLabel && c && (h.shared || owner.value || confirmed[c.id]))
    h.workspaceLabel = { host: c.id, title: rosterTitle(c), original: h.name }
  const label = h.workspaceLabel
  if (!label) {
    h.name = nickname || h.info.name || h.name
    return
  }
  label.pending = nickname
  h.name = nickname || h.info.name || roster.value?.hosts.find((c) => c.id === label.host)?.name || h.origin
}

function receiveName(h: Host, c: Computer, result: Result) {
  const name = result.computerName
  if (!name || name.host !== c.id || !Number.isSafeInteger(name.version) || name.version < 0) return
  const old = h.workspaceLabel?.host === c.id ? h.workspaceLabel : undefined
  const pending = old?.pending
  const label = name.nickname || c.name || h.info.name || c.origin
  // A second edit while a request was in flight must survive its response.
  const keep = pending !== undefined && pending !== result.sentName
  if (pending !== undefined && !keep && pending !== name.nickname)
    notify('另一端已更新电脑名称，已同步为「' + label + '」。如需更改，请重新编辑。')
  const next = {
    host: c.id,
    title: label,
    original: old?.original ?? h.name,
    version: name.version,
    nickname: name.nickname,
    pending: keep ? pending : undefined,
  }
  if (JSON.stringify(old) === JSON.stringify(next) && (keep || h.name === label)) return
  h.workspaceLabel = next
  if (!keep) h.name = label
  persist()
}

// An independent management pairing may sync names without becoming a member ticket.
function syncDisplayNames(r?: Roster) {
  let changed = false
  for (const h of hosts.value) {
    const last = h.workspaceLabel
    const id = h.shared || h.info.workspaceHost || last?.host
    const c = r?.hosts.find((v) => v.id === id && v.origin === h.origin)
    if (
      !r ||
      !c ||
      h.revoked ||
      c.removed ||
      (!owner.value && !permitted(r, c)) ||
      (h.info.workspaceHost && h.info.workspaceHost !== id)
    ) {
      if (last) {
        if (!owner.value) h.name = last.original
        delete h.workspaceLabel
        changed = true
      }
      continue
    }
    if (!h.shared && last?.host !== c.id && !confirmed[c.id]) continue
    if (last?.host === c.id && (last.version !== undefined || last.pending !== undefined)) continue
    const label = rosterTitle(c)
    if (last?.host === c.id && last.title === label && h.name === label) continue
    h.workspaceLabel = { host: c.id, title: label, original: last?.original ?? h.name }
    h.name = label
    changed = true
  }
  if (changed) persist()
}

async function receiveOrder(remote?: Result['hostOrder'], sentVersion?: number) {
  if (!remote || !identity.value || !roster.value) return
  if (!Number.isSafeInteger(remote.version) || remote.version < 0 || !Array.isArray(remote.hosts)) return
  const local = identity.value.order
  const localVersion = local?.version ?? 0
  if (remote.version > localVersion) {
    const next = structuredClone(identity.value)
    next.order = { version: remote.version, hosts: [...remote.hosts] }
    await install(next)
    return
  }
  if (local && local.pending && remote.version === local.version && sentVersion === local.version) {
    const next = structuredClone(identity.value)
    next.order = { version: remote.version, hosts: [...remote.hosts] }
    await install(next)
  }
}

export function reorderHosts(orderedIds: string[]) {
  const byId = new Map(hosts.value.map((h) => [h.id, h]))
  const next: Host[] = []
  const seen = new Set<string>()
  for (const id of orderedIds) {
    const h = byId.get(id)
    if (h && !seen.has(id)) {
      seen.add(id)
      next.push(h)
    }
  }
  for (const h of hosts.value) {
    if (!seen.has(h.id)) next.push(h)
  }
  if (next.some((h, i) => h !== hosts.value[i])) {
    hosts.value = next
    persist()
  }
  void exclusive(async () => {
    await ready
    if (!identity.value || !roster.value) return
    const r = roster.value
    const activeIds = new Set(r.hosts.filter((c) => !c.removed).map((c) => c.id))
    const wsOrder: string[] = []
    const added = new Set<string>()
    for (const h of hosts.value) {
      const id = workspaceHostId(h, r)
      if (id && activeIds.has(id) && !added.has(id)) {
        added.add(id)
        wsOrder.push(id)
      }
    }
    for (const id of effectiveOrderIds(r, identity.value.order)) {
      if (!added.has(id)) {
        added.add(id)
        wsOrder.push(id)
      }
    }
    if (!wsOrder.length) return
    const prev = effectiveOrderIds(r, identity.value.order)
    if (wsOrder.length === prev.length && wsOrder.every((id, i) => id === prev[i])) return
    const nextOrder: HostOrder = {
      version: (identity.value.order?.version ?? 0) + 1,
      hosts: wsOrder,
      pending: true,
    }
    if (owner.value) {
      await edit(
        (draft) => {
          const rank = new Map(wsOrder.map((id, i) => [id, i]))
          draft.hosts.sort((a, b) => (rank.get(a.id) ?? 999) - (rank.get(b.id) ?? 999))
        },
        undefined,
        nextOrder,
      )
    } else {
      const state = structuredClone(identity.value)
      state.order = nextOrder
      await install(state)
    }
    await synchronize()
  }).catch(notify)
}

async function applyResult(c: Computer, result: Result) {
  if (result.pending) throw Error('请在电脑管理页确认共享')
  const current = roster.value!
  const remote = crypto.verify(result.envelope, current.root)
  if (remote.revision > current.revision) await install({ ...identity.value!, envelope: result.envelope })
  const updated = roster.value!.hosts.find((h) => h.id === c.id && h.origin === c.origin)
  let h = hostFor(c)
  if (!owner.value) {
    if (!updated || !permitted(roster.value!, updated)) throw Error('已停止共享或禁止访问')
    if (result.bound && h && h.shared && confirmed[c.id] !== remote.revision) void refresh(h)
    if (result.bound && h && !h.shared) {
      h.shared = c.id
      persist()
      void refresh(h)
    }
    if (result.id && !h) {
      const old = hosts.value.find((d) => d.origin === c.origin && d.revoked)
      if (result.renewedFrom) {
        if (!old || old.id !== result.renewalId || old.shared !== c.id) throw Error('原配对已变化，无法续期')
        await invoke('renew', { id: old.id, replacement: result.id })
        const index = hosts.value.indexOf(old)
        if (index < 0) throw Error('电脑已移除')
        // Never un-revoke the old object. Its pending HTTP responses and
        // editor callbacks still refer to the expired credential.
        h = makeHost({ ...old, local: !!result.local, revoked: false })
        hosts.value[index] = h
        persist()
        await restoreFirstDrafts(h).catch(notify)
      } else {
        if (old) await removeHost(old)
        h = makeHost({
          id: result.id,
          origin: c.origin,
          local: !!result.local,
          os: updated.os || '',
          name: rosterTitle(updated),
          shared: c.id,
          policy: updated.policy,
          user: updated.ssh?.username || '',
          port: updated.ssh?.port || 22,
        })
        hosts.value.push(h)
      }
      persist()
      void refresh(h)
    } else if (result.id) throw Error('已存在此电脑的配对')
  }
  confirmed[c.id] = remote.revision
  if (result.quickPromptRequest && remote.revision === roster.value!.revision)
    promptRequests[c.id] = {
      root: remote.root,
      id: result.quickPromptRequest.id,
      peer: result.quickPromptRequest.peer,
    }
  else delete promptRequests[c.id]
  statuses[c.id] = updated?.removed ? '已停止共享' : !owner.value && !h?.shared ? '保留独立配对' : '已同步'
  if (h && updated && !updated.removed) {
    receiveName(h, updated, result)
    if (h.workspaceLabel?.pending !== undefined)
      statuses[c.id] = result.computerName ? '名称待同步' : '名称待同步，请升级 Orbit Core'
  }
  await receiveOrder(result.hostOrder, result.sentOrder)
  applyHostOrder(roster.value, identity.value?.order)
}
async function synchronize(enrollId?: string) {
  await ready
  requireReady()
  syncing.value = true
  try {
    const devices = hosts.value.filter((h) => !h.revoked)
    await Promise.all(
      devices.map(async (h) => {
        try {
          h.info = await readHost(h)
        } catch (e) {
          h.error = String(e)
          h.route = ''
        }
      }),
    )
    if (!identity.value && (enrollId || devices.some((h) => h.info.workspaceEnroll === '1' && h.route)))
      await create()
    if (!identity.value) return
    if (owner.value) {
      for (const h of devices) {
        const id = h.info.workspaceHost
        if (!id || h.revoked || !h.route || h.shared) continue
        const old = roster.value!.hosts.find((c) => c.id === id)
        if (old?.removed || (!old && id !== enrollId && !h.info.workspaceOwner && !h.info.workspaceEnroll))
          continue
        const next = profile(h, old)
        if (JSON.stringify(next) !== JSON.stringify(old) || (localKind && !roster.value!.ownerDeviceKind))
          await edit((r) => {
            const index = r.hosts.findIndex((c) => c.id === id)
            if (index >= 0) r.hosts[index] = next
            else r.hosts.push(next)
          })
      }
    }
    // All hosts exchange the same signed snapshot. Apply newer revisions serially.
    for (let pass = 0; pass < 2; pass++) {
      const r = roster.value!
      const list = r.hosts.filter((c) => owner.value || (!paused(c.id) && !c.removed))
      const responses = await Promise.allSettled(list.map((c) => talk(c, c.id === enrollId)))
      for (const [index, response] of responses.entries()) {
        const c = list[index]
        try {
          if (response.status === 'rejected') throw response.reason
          await applyResult(c, response.value)
        } catch (e) {
          if (String(e).includes('此电脑已禁止访问')) {
            const invalid = hosts.value.find((h) => h.shared === c.id && h.revoked)
            if (invalid) await removeHost(invalid)
          }
          delete confirmed[c.id]
          delete promptRequests[c.id]
          delete limits[c.id]
          statuses[c.id] = String(e)
          if (
            response.status === 'fulfilled' &&
            response.value.id &&
            !hosts.value.some((h) => h.id === response.value.id)
          )
            await invoke('forget', { id: response.value.id })
          const h = hostFor(c)
          if (
            !owner.value &&
            h &&
            e instanceof CoreError &&
            e.code === 'workspace_denied' &&
            (h.shared || !h.info.manageAccess)
          )
            await removeHost(h)
        }
      }
      const next = roster.value!
      syncDisplayNames(next)
      if (!owner.value) {
        for (const h of hosts.value.filter((h) => h.shared)) {
          const c = next.hosts.find((c) => c.id === h.shared && c.origin === h.origin)
          if (!c || !permitted(next, c)) {
            await removeHost(h)
            continue
          }
          const previous = r.hosts.find((p) => p.id === c.id)
          const policyChanged = previous?.policy !== c.policy && h.policy !== c.policy
          const osChanged = c.os && previous?.os !== c.os && h.os !== c.os
          if (policyChanged) h.policy = c.policy
          if (osChanged && c.os) h.os = c.os
          if (policyChanged || osChanged) persist()
          if (policyChanged) void refresh(h)
        }
      }
      if (next.revision === r.revision) break
    }
    if (owner.value)
      await Promise.all(
        roster.value!.hosts.map(async (c) => {
          const h = hostFor(c)
          if (!h || !confirmed[c.id] || !h.info.unifiedAccess) return
          try {
            limits[c.id] = await api(h, 'access/policy')
          } catch {
            delete limits[c.id]
          }
        }),
      )
  } finally {
    syncing.value = false
  }
}
export function syncSpace(id?: string) {
  return exclusive(() => synchronize(id))
}
export function backgroundSync() {
  if (!inviting.value && !syncing.value) void syncSpace().catch(notify)
}
export async function joinSpace(result: ReturnType<typeof crypto.openReply>) {
  await exclusive(async () => {
    await ready
    requireReady()
    if (identity.value) throw Error('此客户端已有工作空间，请先退出')
    await install({ secret: result.secret, envelope: result.envelope, paused: [], used: {} })
    await synchronize()
  })
}
export function authorize(j: Join, prompt: boolean) {
  return exclusive(() =>
    edit((r) => {
      if (r.clients.some((m) => m.key === j.key) || j.key === r.root) throw Error('此设备已加入')
      r.clients.push({ key: j.key, name: j.name, prompt, deviceKind: knownDeviceKind(j.deviceKind) })
    }, j),
  )
}
type Signal = { aborted: boolean }
function check(signal: Signal, expires: number) {
  if (signal.aborted) throw Error('邀请已取消')
  crypto.checkTime(expires)
}
export async function receive(url: string, name: string, signal: Signal) {
  const o = crypto.offer(url),
    id = crypto.linkID(url),
    keys = crypto.requestKeys(name, o.expires)
  const request = crypto.sealRequest(o, id, keys.join)
  while (true) {
    check(signal, o.expires)
    try {
      const result = await exchange<{ reply?: string }>(o, 'invite', { id, request })
      check(signal, o.expires)
      if (result.reply) return await joinSpace(crypto.openReply(keys, result.reply, o))
    } catch (e) {
      if (!/连接超时|无法连接 Orbit Core|局域网不可用/.test(String(e))) throw e
    }
    await wait(1100)
  }
}
export async function invite(prompt: boolean, signal: Signal, show: (link: string) => void) {
  await syncSpace()
  const r = roster.value!
  let last: unknown = Error('需要至少一台已同步且支持邀请的 Core')
  for (const c of r.hosts) {
    const h = hostFor(c)
    if (!owner.value || c.removed || !h?.info.workspaceInvite || confirmed[c.id] !== r.revision) continue
    const o: Offer = {
      host: c.id,
      root: r.root,
      origin: c.origin,
      policy: c.policy,
      lan: c.policy === 'tailscaleOnly' ? undefined : c.lan,
      seed: crypto.random(),
      expires: crypto.now() + 120,
      prompt,
    }
    if (crypto.link('invite', o).length > 1800 || (c.policy === 'lanOnly' && !c.lan)) continue
    const url = crypto.link('invite', o),
      id = crypto.linkID(url)
    const post = (action: string, reply?: string) =>
      api<{ request?: string }>(h, 'workspace/invite', { action, id, reply })
    check(signal, o.expires)
    try {
      await post('open')
    } catch (e) {
      last = e
      continue
    }
    show(url)
    while (true) {
      await wait(1000)
      check(signal, o.expires)
      let packet
      try {
        packet = await post('poll')
      } catch (e) {
        if (e instanceof CoreError) throw e
        continue
      }
      if (!packet.request) continue
      check(signal, o.expires)
      if (roster.value !== r) throw Error('权限已变化，请重新邀请')
      const j = crypto.openRequest(o, id, packet.request)
      const envelope = await authorize(j, prompt)
      const reply = crypto.b64(crypto.sealReply(j, envelope))
      show('')
      do {
        try {
          await post('reply', reply)
          return '已授权「' + j.name + '」'
        } catch (e) {
          if (e instanceof CoreError) break
          await wait(1000)
        }
      } while (!signal.aborted && crypto.now() < o.expires)
      throw Error('已授权但未确认送达，请核对客户端列表后再邀请')
    }
  }
  throw last
}
