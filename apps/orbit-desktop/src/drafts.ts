import { bytesToHex } from '@noble/hashes/utils.js'
import { sha256 } from '@noble/hashes/sha2.js'
import { api, type Tab } from './workspace'
import { load, encodedSave } from './store'
export type Settings = Record<string, string>
export interface QueueItem {
  id: string
  text: string
  mode: string
  failed?: boolean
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
interface StoredFile {
  name: string
  type: string
  data: string
}
export interface Draft {
  text: string
  files: StoredFile[]
  pending?: Pending
  settings?: Settings
  edit?: string
}

export function requiresIdle(text: string) {
  const trimmed = text.trim()
  if (!trimmed.startsWith('/')) return false
  const name = trimmed.slice(1).trim().split(/\s+/)[0]
  return !!name && !name.startsWith('$') && !name.includes('/') && !name.includes('\\')
}
const encoded = new WeakMap<File, Promise<string>>()
export function base64(data: Blob) {
  if (data instanceof File && encoded.has(data)) return encoded.get(data)!
  const result = new Promise<string>((resolve, reject) => {
    const read = new FileReader()
    read.onerror = () => reject(Error('无法读取附件'))
    read.onload = () => resolve(String(read.result).split(',')[1])
    read.readAsDataURL(data)
  })
  if (data instanceof File) encoded.set(data, result)
  return result
}
export function unpackFile(f: StoredFile) {
  return new File([Uint8Array.from(atob(f.data), (c) => c.charCodeAt(0))], f.name, { type: f.type })
}
export function loadDraft(t: Tab) {
  return load<Draft>(t.host.id, 'draft/' + t.session.id)
}
export function saveDraft(
  t: Tab,
  text: string,
  files: File[],
  settings: Settings,
  pending?: Pending,
  edit?: string,
) {
  const copy = files.slice(),
    options = { ...settings }
  return encodedSave(t.host.id, 'draft/' + t.session.id, async () => {
    if (!text && !copy.length && !pending && !edit && !Object.keys(options).length) return
    return {
      text,
      settings: options,
      pending,
      edit,
      files: await Promise.all(
        copy.map(async (f) => ({ name: f.name, type: f.type, data: await base64(f) })),
      ),
    }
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
