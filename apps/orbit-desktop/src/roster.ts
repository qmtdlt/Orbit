import { ed25519, x25519 } from '@noble/curves/ed25519.js'
import { hkdf } from '@noble/hashes/hkdf.js'
import { sha256 } from '@noble/hashes/sha2.js'
import { bytesToHex, concatBytes, randomBytes, utf8ToBytes as utf8 } from '@noble/hashes/utils.js'
import { chacha20poly1305 } from '@noble/ciphers/chacha.js'
import type { Device } from './workspace'
import { localKind } from './deviceKind'

export const accessModes = { inherit: '跟随默认', prompt: '允许提问', read: '只读', deny: '禁止访问' }
export interface Member {
  key: string
  name: string
  deviceKind?: string
  prompt: boolean
  access?: Record<string, keyof typeof accessModes>
}
export interface Computer {
  id: string
  name?: string
  nickname?: string
  os?: string
  origin: string
  policy: Device['policy']
  removed: boolean
  lan?: { key: string; port: number; addresses: string[] }
  ssh?: { username: string; port: number }
}
export interface Roster {
  root: string
  ownerDeviceKind?: string
  revision: number
  hosts: Computer[]
  clients: Member[]
}
export interface Envelope {
  payload: string
  signature: string
}
export interface Join {
  key: string
  transport: string
  name: string
  deviceKind?: string
  expires: number
}
export interface Offer extends Pick<Computer, 'origin' | 'policy' | 'lan'> {
  host: string
  root: string
  seed: string
  expires: number
  prompt: boolean
}
export const now = () => Math.floor(Date.now() / 1000)
function b64(bytes: Uint8Array) {
  let s = ''
  for (let i = 0; i < bytes.length; i += 8192) s += String.fromCharCode(...bytes.subarray(i, i + 8192))
  return btoa(s)
}
const decode = (s: string) => Uint8Array.from(atob(s), (c) => c.charCodeAt(0))
const serialize = (v: unknown) => utf8(JSON.stringify(v))
function parse<T>(bytes: Uint8Array): T {
  try {
    return JSON.parse(new TextDecoder('utf-8', { fatal: true }).decode(bytes))
  } catch {
    throw Error('无法解析邀请或签名清单')
  }
}
export const random = () => b64(randomBytes(32))
export const publicKey = (secret: string) => b64(ed25519.getPublicKey(decode(secret)))
export const sign = (secret: string, text: string) => b64(ed25519.sign(utf8(text), decode(secret)))
export const fingerprint = (root: string) => bytesToHex(sha256(utf8(root)).slice(0, 5)).toUpperCase()
export const code = (j: Join) =>
  bytesToHex(sha256(concatBytes(decode(j.key), decode(j.transport))).slice(0, 4)).toUpperCase()
export const linkID = (url: string) => b64(sha256(utf8(url)))
export function signed(r: Roster, secret: string): Envelope {
  const bytes = serialize({ ...r, ownerDeviceKind: localKind ?? r.ownerDeviceKind })
  return { payload: b64(bytes), signature: b64(ed25519.sign(bytes, decode(secret))) }
}
function validAddress(h: Pick<Computer, 'origin' | 'policy' | 'lan'>) {
  const l = h.lan
  return (
    new URL(h.origin).origin === h.origin &&
    h.origin.startsWith('https://') &&
    ['automatic', 'lanOnly', 'tailscaleOnly'].includes(h.policy) &&
    (!l ||
      (/^[0-9a-f]{64}$/.test(l.key) &&
        Number.isInteger(l.port) &&
        l.port > 0 &&
        l.port < 65536 &&
        Array.isArray(l.addresses)))
  )
}
function key(s: string) {
  return typeof s === 'string' && decode(s).length === 32 && b64(decode(s)) === s
}
function named(j: Member | Join) {
  return key(j.key) && typeof j.name === 'string' && !!j.name.trim() && [...j.name].length <= 48
}
export function verify(e: Envelope, root?: string) {
  const bytes = decode(e.payload)
  const r = parse<Roster>(bytes)
  if (
    bytes.length > 96 * 1024 ||
    !key(r.root) ||
    (root && r.root !== root) ||
    !ed25519.verify(decode(e.signature), bytes, decode(r.root), { zip215: false }) ||
    !Number.isSafeInteger(r.revision) ||
    r.revision < 1 ||
    r.hosts.length > 64 ||
    r.clients.length > 64 ||
    new Set(r.hosts.map((h) => h.id)).size !== r.hosts.length ||
    new Set([r.root, ...r.clients.map((c) => c.key)]).size !== r.clients.length + 1 ||
    !r.hosts.every(
      (h) => typeof h.id === 'string' && !!h.id && validAddress(h) && typeof h.removed === 'boolean',
    ) ||
    !r.clients.every(
      (c) =>
        named(c) &&
        typeof c.prompt === 'boolean' &&
        Object.entries(c.access || {}).every(
          ([id, m]) => r.hosts.some((h) => h.id === id) && Object.hasOwn(accessModes, m),
        ),
    )
  )
    throw Error('工作空间签名或设备清单无效')
  return r
}
export function link(kind: string, data: unknown) {
  return (
    'orbit://workspace/' +
    kind +
    '#' +
    b64(data instanceof Uint8Array ? data : serialize(data))
      .replaceAll('+', '-')
      .replaceAll('/', '_')
      .replace(/=+$/, '')
  )
}
export function unpack(url: string, kind: string) {
  const prefix = 'orbit://workspace/' + kind + '#'
  if (!url.startsWith(prefix) || url.length > (kind === 'accept' ? 262144 : 4096))
    throw Error('请粘贴完整的 Orbit 链接')
  return decode(url.slice(prefix.length).replaceAll('-', '+').replaceAll('_', '/'))
}
export function checkTime(expires: number) {
  if (!Number.isSafeInteger(expires) || expires <= now() || expires > now() + 150)
    throw Error('链接已过期或设备时间不一致，请重新邀请')
}
export function offer(url: string) {
  if (url.length > 1800) throw Error('邀请链接过长')
  const o = parse<Offer>(unpack(url, 'invite'))
  checkTime(o.expires)
  if (
    !key(o.root) ||
    !key(o.seed) ||
    !o.host ||
    typeof o.prompt !== 'boolean' ||
    !validAddress(o) ||
    (o.policy === 'lanOnly' && !o.lan)
  )
    throw Error('邀请信息不完整')
  return o
}
function seal(k: Uint8Array, v: unknown, aad?: Uint8Array) {
  const nonce = randomBytes(12)
  return concatBytes(nonce, chacha20poly1305(k, nonce, aad).encrypt(serialize(v)))
}
function open<T>(k: Uint8Array, packet: Uint8Array, aad?: Uint8Array) {
  return parse<T>(chacha20poly1305(k, packet.slice(0, 12), aad).decrypt(packet.slice(12)))
}
export function validateJoin(j: Join) {
  checkTime(j.expires)
  if (!key(j.transport) || !named(j)) throw Error('请填写 1 到 48 个字符的客户端名称，并核对申请链接')
  return j
}
export const parseJoin = (url: string) => validateJoin(parse<Join>(unpack(url, 'join')))
export function requestKeys(name: string, expires = now() + 120) {
  const secret = random(),
    transport = randomBytes(32)
  const join = validateJoin({
    name: name.trim(),
    deviceKind: localKind,
    key: publicKey(secret),
    transport: b64(x25519.getPublicKey(transport)),
    expires,
  })
  return { secret, transport, join }
}
export const sealRequest = (o: Offer, id: string, j: Join) => b64(seal(decode(o.seed), j, utf8(id)))
export function openRequest(o: Offer, id: string, packet: string) {
  const j = validateJoin(open<Join>(decode(o.seed), decode(packet), utf8(id)))
  if (j.expires !== o.expires) throw Error('申请和邀请时间不匹配')
  return j
}
function derive(j: Join, local: Uint8Array, remote: Uint8Array) {
  return hkdf(sha256, x25519.getSharedSecret(local, remote), decode(j.key), utf8('orbit-join-v1'), 32)
}
export function sealReply(j: Join, e: Envelope) {
  const k = randomBytes(32)
  return concatBytes(x25519.getPublicKey(k), seal(derive(j, k, decode(j.transport)), e))
}
export function openReply(keys: ReturnType<typeof requestKeys>, reply: string | Uint8Array, o?: Offer) {
  const bytes = typeof reply === 'string' ? decode(reply) : reply
  const { join, transport } = keys
  checkTime(join.expires)
  if (bytes.length <= 60 || bytes.length > 180 * 1024) throw Error('授权回复无效')
  const e = open<Envelope>(derive(join, transport, bytes.slice(0, 32)), bytes.slice(32))
  const r = verify(e, o?.root)
  if (
    !r.clients.some(
      (m) =>
        m.key === join.key &&
        m.name === join.name &&
        (!o || (m.prompt === o.prompt && !Object.keys(m.access || {}).length)),
    ) ||
    (o && !r.hosts.some((h) => h.id === o.host && h.origin === o.origin && !h.removed))
  )
    throw Error('邀请与实际授权不匹配')
  return { envelope: e, secret: keys.secret, roster: r }
}
export { b64 }
