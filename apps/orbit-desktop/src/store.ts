import { invoke } from '@tauri-apps/api/core'

// Order saves, restores and removal per computer, including delayed attachment encoding.
const tails = new Map<string, Promise<unknown>>()
const removed = new Set<string>()
function schedule<T>(scope: string, job: () => Promise<T>) {
  const task = (tails.get(scope) ?? Promise.resolve()).catch(() => {}).then(job)
  tails.set(scope, task)
  const done = () => {
    if (tails.get(scope) === task) tails.delete(scope)
  }
  task.then(done, done)
  return task
}
export const beforeClose = new Set<() => void>()
export async function flush() {
  for (const f of beforeClose) f()
  while (tails.size) await Promise.all([...tails.values()])
}
export function load<T>(scope: string, name: string) {
  return schedule(scope, async () => {
    const data = await invoke<string | null>('vault', { scope, name, action: 'read' })
    return data ? (JSON.parse(data) as T) : undefined
  })
}
export function save(scope: string, name: string, value: unknown) {
  if (removed.has(scope)) return Promise.resolve()
  const data = JSON.stringify(value)
  return schedule(scope, () =>
    invoke<void>('vault', { scope, name, action: data === undefined ? 'delete' : 'write', data }),
  )
}
export function encodedSave(scope: string, name: string, encode: () => Promise<unknown>) {
  if (removed.has(scope)) return Promise.resolve()
  return schedule(scope, async () => {
    const data = JSON.stringify(await encode())
    return invoke<void>('vault', { scope, name, action: data === undefined ? 'delete' : 'write', data })
  })
}
export function purge(scope: string) {
  removed.add(scope)
  return schedule(scope, () => invoke<void>('vault', { scope, name: '', action: 'clear' }))
}
