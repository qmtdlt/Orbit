import { computed, ref, shallowRef, watch } from 'vue'
import { invoke } from '@tauri-apps/api/core'
import { listen } from '@tauri-apps/api/event'
import { configureClipboard, localKey, roster } from './space'
import { hosts, notify, policies, type Host } from './workspace'
import { load, save } from './store'
import { localKind } from './deviceKind'

export interface ClipboardItem {
  id: string
  at: number
  key: string
  session?: string
  kind: 'text' | 'file' | 'image'
  name: string
  size: number
}
interface Board {
  links: Record<string, string>
  item?: ClipboardItem | null
  notice?: string
}
export interface RouteChoice {
  policy: keyof typeof policies
  address: string
}
export interface Sharing {
  enabled: boolean
  peers: Record<string, RouteChoice>
  // Keep unconfirmed settings out of the authorized peers, including on older clients.
  paused?: Record<string, RouteChoice>
}
const defaults = (): Sharing => ({ enabled: false, peers: {} })
export const sharing = shallowRef(defaults())
export function copyText(text: string, privateLink = false) {
  if (localKind === 'mac' && sharing.value.enabled)
    return invoke<void>('clip_copy_local', { text, privateLink })
  return navigator.clipboard.writeText(text)
}

export const clipError = ref('')
export const clipStatus = shallowRef<Board>({ links: {} })
const memberHere = computed(
  () =>
    !!roster.value &&
    (roster.value.root === localKey.value || roster.value.clients.some((m) => m.key === localKey.value)),
)
export const clipMembers = computed(() => {
  const space = roster.value
  if (!space || !memberHere.value) return []
  return [{ key: space.root, name: '管理端', deviceKind: space.ownerDeviceKind }, ...space.clients].filter(
    (m) => m.key !== localKey.value,
  )
})
export const clipItem = computed(() => clipStatus.value.item)
export const remoteItem = computed(() =>
  clipItem.value?.key === localKey.value ? undefined : clipItem.value,
)
// Keep only offer IDs and deadlines across tabs and app restarts. A reconnect
// can replay an offer, but must never start a new suggestion window.
const suggestionKey = 'orbit.clipboard.suggestions'
const suggestionWindowMs = 30_000
let suggested: Record<string, number> = {}
export function claimClipSuggestion(item: ClipboardItem) {
  const now = Date.now()
  const expires = item.at + suggestionWindowMs
  if (expires <= now || suggested[item.id]) return 0
  try {
    const saved = JSON.parse(localStorage.getItem(suggestionKey) || '{}')
    if (saved && typeof saved === 'object') suggested = { ...saved, ...suggested }
  } catch {
    // Storage may be unavailable. Still deduplicate within this process.
  }
  suggested = Object.fromEntries(Object.entries(suggested).filter(([, end]) => end > now))
  if (suggested[item.id]) return 0
  suggested[item.id] = expires
  try {
    localStorage.setItem(suggestionKey, JSON.stringify(suggested))
  } catch {
    // Keep the in-memory record.
  }
  return Math.min(suggestionWindowMs, expires - now)
}
export const sourceName = computed(() =>
  clipItem.value?.key === localKey.value
    ? '本机'
    : clipMembers.value.find((m) => m.key === clipItem.value?.key)?.name || '其他设备',
)
export const clipPreview = ref('')
export const previewError = ref('')
export const clipBusy = ref(false)
export const progress = ref(0)
export const limit = 1024 ** 3
export const clipProblem = computed(() => {
  const item = remoteItem.value
  if (!item) return ''
  if (item.size > limit) return '超过共享剪贴板 1 GiB 上限'
  if (!clipStatus.value.links[item.key]) return '来源设备离线，请在对方设备上打开 Orbit'
  return ''
})
export function sizeText(bytes: number) {
  return bytes >= 1024 ** 3
    ? (bytes / 1024 ** 3).toFixed(2) + ' GiB'
    : bytes >= 1024 ** 2
      ? (bytes / 1024 ** 2).toFixed(1) + ' MiB'
      : bytes >= 1024
        ? (bytes / 1024).toFixed(1) + ' KiB'
        : bytes + ' B'
}
export function itemTitle(item: ClipboardItem) {
  return item.kind === 'text' ? '文字' : item.name || (item.kind === 'image' ? '图片' : '文件')
}

const storageKey = computed(() =>
  roster.value && memberHere.value ? 'clipboard/' + roster.value.root + '/' + localKey.value : '',
)
export const clipReady = ref(false)
const targets = computed(() => {
  const out: Record<string, { policy: RouteChoice['policy']; addresses: string[] }> = {}
  if (sharing.value.enabled)
    for (const m of clipMembers.value) {
      const route = sharing.value.peers[m.key]
      if (!route) continue
      const addresses = route.address && allowedAddress(route.address) ? [route.address] : []
      out[m.key] = { policy: route.policy, addresses }
    }
  return out
})

// Older clients could follow a computer's network policy. The clipboard peer may
// be a different device, so only keep the address entered for the peer itself.
function migrateLinkedPeers(settings: Sharing) {
  let changed = false
  for (const [key, route] of Object.entries(settings.peers)) {
    if (!('host' in route)) continue
    changed = true
    const host = hosts.value.find((h) => h.id === route.host && !h.revoked)
    if (route.host && (!host || !Object.hasOwn(policies, host.policy))) {
      settings.paused ??= {}
      settings.paused[key] = { policy: route.policy, address: route.address }
      delete settings.peers[key]
    } else {
      settings.peers[key] = { policy: host?.policy ?? route.policy, address: route.address }
    }
  }
  if (changed && !Object.keys(settings.peers).length) settings.enabled = false
  return changed
}

export function allowedAddress(ip: string) {
  const parts = ip.split('.')
  if (parts.length !== 4 || !parts.every((s) => /^([1-9][0-9]{0,2}|0)$/.test(s) && Number(s) < 256))
    return false
  const [a, b] = parts.map(Number)
  return (
    a === 10 ||
    (a === 192 && b === 168) ||
    (a === 172 && b >= 16 && b <= 31) ||
    (a === 100 && b >= 64 && b <= 127)
  )
}

let serial = Promise.resolve()
let generation = 0,
  reads = 0
let started = false
async function refresh() {
  const seq = ++reads,
    epoch = generation
  if (!started) return
  try {
    const data = await invoke<Board>('clip_status')
    if (epoch !== generation || seq !== reads) return
    if (data.notice && data.notice !== clipStatus.value.notice) notify(data.notice)
    clipStatus.value = data
  } catch (e) {
    if (epoch === generation) clipError.value = String(e)
  }
}
function configure() {
  const epoch = ++generation
  started = false
  clipStatus.value = { links: {} }
  serial = serial.then(async () => {
    if (epoch !== generation) return
    try {
      await configureClipboard(targets.value)
      if (epoch !== generation) return
      started = !!Object.keys(targets.value).length
      clipError.value = ''
      await refresh()
    } catch (e) {
      if (epoch === generation) {
        clipError.value = String(e)
        notify(e)
      }
    }
  })
}
export async function updateSharing(settings: Sharing) {
  const key = storageKey.value
  if (!key || !clipReady.value) throw Error('请先加入工作空间')
  if (settings.enabled && sharing.value.paused) {
    const paused = { ...sharing.value.paused }
    for (const id of Object.keys(settings.peers)) delete paused[id]
    if (Object.keys(paused).length) settings.paused = paused
  }
  await save('account', key, settings)
  if (key !== storageKey.value) throw Error('工作空间已经切换')
  const retry = !!clipError.value
  sharing.value = settings
  if (retry) configure()
}
export function startClipboard() {
  const listeners = [
    listen('clip-changed', () => void refresh()),
    listen<{ id: string; bytes: number }>('clip-progress', ({ payload: p }) => {
      if (clipBusy.value && p.id === clipItem.value?.id) progress.value = p.bytes
    }),
  ]
  const stopConfig = watch(() => JSON.stringify(targets.value), configure, { flush: 'sync' })
  const stopMembers = watch(
    clipMembers,
    (members) => {
      const key = storageKey.value
      if (!key || !clipReady.value) return
      const ids = new Set(members.map((m) => m.key))
      const peers = { ...sharing.value.peers }
      const paused = { ...sharing.value.paused }
      const removed = [...Object.keys(peers), ...Object.keys(paused)].filter((id) => !ids.has(id))
      if (removed.length) {
        for (const id of removed) {
          delete peers[id]
          delete paused[id]
        }
        sharing.value = { enabled: sharing.value.enabled && !!Object.keys(peers).length, peers, paused }
        void save('account', key, sharing.value).catch(notify)
      }
    },
    { flush: 'sync' },
  )
  const stopKey = watch(
    storageKey,
    async (key, previous) => {
      sharing.value = defaults()
      clipReady.value = false
      if (previous && previous !== key) void save('account', previous, undefined).catch(notify)
      if (!key) return
      try {
        const s = await load<Sharing>('account', key)
        if (key !== storageKey.value) return
        if (s && migrateLinkedPeers(s)) {
          await save('account', key, s)
          if (key !== storageKey.value) return
          if (Object.keys(s.paused ?? {}).length) {
            notify('部分设备的剪贴板共享已暂停，请重新勾选并确认连接方式。')
          }
        }
        clipReady.value = true
        if (s) sharing.value = s
      } catch (e) {
        if (key === storageKey.value) clipError.value = String(e)
      }
    },
    { immediate: true, flush: 'sync' },
  )
  return () => {
    stopConfig()
    stopMembers()
    stopKey()
    sharing.value = defaults()
    configure()
    listeners.forEach((p) => void p.then((f) => f()))
  }
}

// Only cache a preview for the current offer. Never persist it in chat history.
let pendingPreview: ClipboardItem | undefined
watch(
  [() => remoteItem.value?.id, () => remoteItem.value?.session],
  ([id], [oldID]) => {
    if (id !== oldID) clipPreview.value = ''
    pendingPreview = undefined
    previewError.value = ''
  },
  { flush: 'sync' },
)
export async function previewLatest() {
  const item = remoteItem.value
  if (!item || item.kind === 'file' || clipProblem.value || clipPreview.value || pendingPreview?.id === item.id)
    return
  pendingPreview = item
  previewError.value = ''
  try {
    const preview = await invoke<string>('clip_pull', { id: item.id, action: 'preview' })
    if (pendingPreview === item && remoteItem.value?.id === item.id) clipPreview.value = preview
  } catch (e) {
    if (pendingPreview === item) previewError.value = String(e)
  } finally {
    if (pendingPreview === item) pendingPreview = undefined
  }
}
export function attachmentProblem(item: ClipboardItem, host: Host, files: File[], existing: string) {
  const max = (name: string, cap: number) => {
    const n = Number(host.info[name])
    return Number.isSafeInteger(n) && n > 0 ? Math.min(cap, n) : cap
  }
  if (item.kind === 'text') {
    const cap = max('chatTextBytes', 32768)
    return item.size + new TextEncoder().encode(existing).length > cap
      ? '插入后消息会超过 ' + sizeText(cap)
      : ''
  }
  if (host.info.mode && item.kind === 'file' && host.info.chatFiles !== '1') return '当前电脑不支持文件附件'
  if (host.info.mode && host.info.chatDelivery !== '1') return '当前电脑不支持发送附件'
  if (item.kind === 'image' && /\.(heic|heif|webp|avif|svg|bmp|tiff?)$/i.test(item.name))
    return '此格式暂不支持作为聊天图片'
  const count = max('chatAttachmentCount', host.info.multiImage === '1' || !host.info.mode ? 9 : 1)
  const image = max('chatImageBytes', 8 << 20),
    total = max('chatAttachmentBytes', 20 << 20)
  if (files.length >= count) return '每条消息最多 ' + count + ' 个附件'
  if (item.kind === 'image' && item.size > image) return '单张图片上限为 ' + sizeText(image)
  if (item.size + files.reduce((sum, f) => sum + f.size, 0) > total)
    return '附件合计上限为 ' + sizeText(total)
  return ''
}

export async function receiveClip<T>(item: ClipboardItem, action: 'copy' | 'save' | 'attach') {
  if (clipBusy.value) throw Error('正在接收其他内容')
  if (remoteItem.value?.id !== item.id) throw Error('共享剪贴板已更新，请重新确认')
  if (clipProblem.value) throw Error(clipProblem.value)
  claimClipSuggestion(item)
  clipBusy.value = true
  progress.value = 0
  try {
    const reply = await invoke<T>('clip_pull', { id: item.id, action })
    if (action === 'attach' && remoteItem.value?.id !== item.id) throw Error('共享剪贴板已更新，请重新确认')
    return reply
  } finally {
    clipBusy.value = false
    progress.value = 0
  }
}
export function cancelClip() {
  void invoke('clip_cancel').catch(notify)
}
export async function saveLatest(action: 'copy' | 'save' = 'save') {
  const item = remoteItem.value
  if (!item) return
  try {
    if (await receiveClip<boolean>(item, action))
      notify(action === 'copy' ? '已复制到本机剪贴板' : '已保存到本机')
  } catch (e) {
    notify(e)
  }
}
export async function publishFile() {
  try {
    if (await invoke<boolean>('clip_publish_file')) await refresh()
  } catch (e) {
    notify(e)
  }
}
