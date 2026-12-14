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
const waitingEdits = new WeakMap<Promise<unknown>, { name: string; run: () => Promise<void> }>()

export function encodedSave(
  scope: string,
  name: string,
  encode: (reuse: boolean) => Promise<unknown>,
  committed: (blobs: string[]) => void,
  editOnly: boolean,
) {
  if (removed.has(scope)) return Promise.resolve()
  const run = async () => {
    // A File may have been removed from a previous snapshot and later reattached.
    // In that case the native store requests its bytes before replacing the draft.
    for (const reuse of [true, false]) {
      const data = JSON.stringify(await encode(reuse))
      const result = await invoke<string | null>('vault', {
        scope,
        name,
        action: data === undefined ? 'delete' : 'write',
        data,
      })
      if (result === 'missing-blob') continue
      if (result) committed(JSON.parse(result))
      return
    }
    throw Error('草稿附件保存失败')
  }
  if (!editOnly) return schedule(scope, run)

  // Only replace the tail job before it starts. A read, send, queue edit or
  // deletion between two autosaves is an ordering boundary.
  const tail = tails.get(scope)
  const pending = tail && waitingEdits.get(tail)
  if (pending?.name === name) {
    pending.run = run
    return tail as Promise<void>
  }
  const job = { name, run }
  const task: Promise<void> = schedule(scope, () => {
    waitingEdits.delete(task)
    return job.run()
  })
  waitingEdits.set(task, job)
  return task
}
export function purge(scope: string) {
  removed.add(scope)
  return schedule(scope, () => invoke<void>('vault', { scope, name: '', action: 'clear' }))
}
