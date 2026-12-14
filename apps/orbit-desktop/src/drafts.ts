import { bytesToHex } from '@noble/hashes/utils.js'
import { sha256 } from '@noble/hashes/sha2.js'
import { api, indexFirstDraft, unindexFirstDraft, type Tab } from './workspace'
import { load, encodedSave } from './store'
export type Settings = Record<string, string>
export interface QueueItem {
  id: string
  text: string
  mode: string
  failed?: boolean
  attempting?: boolean
  settingsFailed?: boolean
  sendNow?: boolean
  image?: string
  images?: string[]
  files?: { name: string; id?: string }[]
  settings?: Settings
}
export interface Pending {
  requestId: string
  mode: string
  settings?: Settings
}
export interface LocalSend extends Pending {
  text: string
  files: File[]
  failure?: string
  uncertain?: boolean
}
interface StoredFile {
  name: string
  type: string
  data: string
  blob?: string
}
export interface Draft {
  text: string
  files: StoredFile[]
  pending?: Pending
  outgoing?: (Omit<LocalSend, 'files'> & { files: StoredFile[] })[]
  settings?: Settings
  edit?: string
  editChanged?: boolean
  messageOnly?: boolean
}

export function isImageUpload(file: File) {
  return ['image/jpeg', 'image/png', 'image/gif'].includes(file.type)
}
export function requiresIdle(text: string) {
  const trimmed = text.trim()
  if (!trimmed.startsWith('/')) return false
  const name = trimmed.slice(1).trim().split(/\s+/)[0]
  return !!name && !name.startsWith('$') && !name.includes('/') && !name.includes('\\')
}
const encoded = new WeakMap<File, Promise<string>>()
const blobs = new WeakMap<File, string>()
export function base64(data: Blob) {
  if (data instanceof File && encoded.has(data)) return encoded.get(data)!
  const result = new Promise<string>((resolve, reject) => {
    const read = new FileReader()
    read.onerror = () => {
      if (data instanceof File) encoded.delete(data)
      reject(Error('无法读取附件'))
    }
    read.onload = () => resolve(String(read.result).split(',')[1])
    read.readAsDataURL(data)
  })
  if (data instanceof File) encoded.set(data, result)
  return result
}
export function unpackFile(f: StoredFile) {
  const file = new File([Uint8Array.from(atob(f.data), (c) => c.charCodeAt(0))], f.name, { type: f.type })
  if (f.blob) blobs.set(file, f.blob)
  return file
}
export function loadDraft(t: Tab) {
  return load<Draft>(t.host.id, 'draft/' + (t.draftPrefix || '') + t.session.id)
}
function packFiles(files: File[], reuse: boolean) {
  return Promise.all(
    files.map(async (f) => {
      const blob = reuse ? blobs.get(f) : undefined
      return { name: f.name, type: f.type, blob, data: blob ? undefined : await base64(f) }
    }),
  )
}
// A clear completing after the next edit must not remove the new draft's index.
const latestDraftSave = new Map<string, symbol>()
export function saveDraft(
  t: Tab,
  text: string,
  files: File[],
  settings: Settings,
  outgoing: LocalSend[],
  edit?: string,
  editChanged = false,
  messageOnly = !!edit,
) {
  if (t.host.revoked || t.draftPrefix !== t.host.draftPrefix)
    return Promise.reject(Error('电脑授权已改变，请重新打开对话'))
  const copy = files.slice(),
    options = { ...settings },
    pending = outgoing.map((item) => ({ ...item, files: item.files.slice() }))
  const keepFirst = t.firstId && (text || copy.length || pending.length || edit)
  const index = keepFirst ? indexFirstDraft(t, text || copy[0]?.name || pending[0]?.text || '') : undefined
  const saved = encodedSave(
    t.host.id,
    'draft/' + (t.draftPrefix || '') + t.session.id,
    async (reuse) => {
      if (!text && !copy.length && !pending.length && !edit && !Object.keys(options).length) return
      return {
        text,
        settings: options,
        outgoing: await Promise.all(
          pending.map(async (item) => ({ ...item, files: await packFiles(item.files, reuse) })),
        ),
        edit,
        editChanged: edit ? editChanged : undefined,
        messageOnly: messageOnly || undefined,
        files: await packFiles(copy, reuse),
      }
    },
    (ids) => {
      // Native commit returns attachment IDs in draft order, followed by pending sends.
      const all = copy.concat(pending.flatMap((item) => item.files))
      if (ids.length === all.length) all.forEach((f, i) => blobs.set(f, ids[i]))
    },
    !pending.length && !edit && !!(text || copy.length || Object.keys(options).length),
  )
  const key = t.host.id + '/' + (t.draftPrefix || '') + t.session.id
  const token = Symbol()
  latestDraftSave.set(key, token)
  // Unlink the index only after a successful commit. A failed clear must
  // leave the previous encrypted snapshot reachable.
  return Promise.all([index, saved])
    .then(async () => {
      if (!keepFirst && latestDraftSave.get(key) === token) await unindexFirstDraft(t)
    })
    .finally(() => {
      if (latestDraftSave.get(key) === token) latestDraftSave.delete(key)
    })
}
export async function queueFiles(tab: Tab, path: string, item: QueueItem, lease: string) {
  const files: File[] = []
  let size = 0
  function append(id: string | undefined, data: string, name?: string) {
    const bytes = Uint8Array.from(atob(data), (c) => c.charCodeAt(0))
    size += bytes.length
    if (size > 20 * 1024 * 1024 || bytesToHex(sha256(bytes)) !== id)
      throw Error('排队附件不完整，已保留原消息')
    const ext = data.startsWith('/9j') ? 'jpeg' : data.startsWith('R0l') ? 'gif' : 'png'
    files.push(
      new File([bytes], name || '图片' + (files.length + 1) + '.' + ext, {
        type: name ? 'application/octet-stream' : 'image/' + ext,
      }),
    )
  }
  for (const id of item.images || (item.image ? [item.image] : []))
    append(id, await api(tab.host, path + 'images/' + id))
  for (const [index, file] of (item.files || []).entries()) {
    if (!file.id || !tab.host.info.outboxFile) throw Error('请更新 Core 后再编辑带文件的消息')
    append(file.id, await api(tab.host, path + 'outbox/file', { lease, id: item.id, index }), file.name)
  }
  return files
}
