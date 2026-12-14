import type { Settings } from './drafts'
import type { SessionOption } from './session'
import type { Agent } from './workspace'

const engineKeys = ['model', 'reasoning_effort', 'fast-mode']

// Approval is scoped to the paired machine. Older clients also stored the
// model there, so keep it as a fallback until the first explicit selection.
function pairedKey(host: string, agent: Agent) {
  return 'orbit.engine.' + host + '.' + agent
}
function engineKey(agent: Agent) {
  return 'orbit.newChat.' + agent
}
function read(key: string): Settings {
  return JSON.parse(localStorage.getItem(key) || '{}')
}
export function approvalDefaults(host: string, agent: Agent): Settings {
  const { mode } = read(pairedKey(host, agent))
  return mode ? { mode } : {}
}
export function rememberApproval(host: string, agent: Agent, mode: string) {
  const key = pairedKey(host, agent)
  localStorage.setItem(key, JSON.stringify({ ...read(key), mode }))
}

// Capture the whole visible combination on the user's gesture, including
// pending choices. An older request or queue receipt must never write it back.
let sequence = 0
const latest = new Map<Agent, number>()
export function engineSelection(
  agent: Agent,
  options: SessionOption[] | undefined,
  pending: Settings,
  id: string,
  value: string,
) {
  if (!engineKeys.includes(id)) return
  const option = options?.find((o) => o.configId === id)
  if (!option?.options.some((o) => o.value === value) || (pending[id] || option.currentValue) === value)
    return
  const selected: Settings = {}
  const revision = ++sequence
  for (const key of engineKeys) {
    const current =
      key === id ? value : pending[key] || options?.find((o) => o.configId === key)?.currentValue
    if (current) selected[key] = current
  }
  return {
    selected,
    confirm() {
      if ((latest.get(agent) ?? 0) >= revision) return
      latest.set(agent, revision)
      localStorage.setItem(engineKey(agent), JSON.stringify(selected))
    },
  }
}

export function creationDefaults(host: string, agent: Agent, capabilities: Settings) {
  const key = engineKey(agent)
  const values = read(localStorage.getItem(key) === null ? pairedKey(host, agent) : key)
  const body: Settings = {}
  const onConnect: Settings = {}
  // Older Cores reject unknown request fields. Only a newly created editor
  // gets the one-time fallback, never a restored tab or a subsequent lease.
  for (const id of engineKeys) {
    if (!values[id]) continue
    const flag = id === 'fast-mode' ? 'sessionFastMode' : 'sessionDefaults'
    const target = capabilities[flag] === '1' ? body : onConnect
    target[id] = values[id]
  }
  return { body, onConnect }
}
