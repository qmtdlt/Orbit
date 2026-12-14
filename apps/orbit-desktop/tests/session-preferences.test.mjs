import assert from 'node:assert/strict'
import { beforeEach, test } from 'node:test'
import {
  approvalDefaults,
  creationDefaults,
  engineSelection,
  rememberApproval,
} from '../src/sessionPreferences.ts'

const storage = new Map()
Object.defineProperty(globalThis, 'localStorage', {
  configurable: true,
  value: {
    getItem: (key) => storage.get(key) ?? null,
    setItem: (key, value) => storage.set(key, value),
  },
})
beforeEach(() => storage.clear())

const modern = { sessionDefaults: '1', sessionFastMode: '1' }
const options = [
  { configId: 'model', currentValue: 'A', options: [{ value: 'A' }, { value: 'B' }] },
  { configId: 'reasoning_effort', currentValue: 'high', options: [{ value: 'low' }, { value: 'high' }] },
  { configId: 'fast-mode', currentValue: 'off', options: [{ value: 'off' }, { value: 'on' }] },
]

test('historical sessions get approval only, even with a legacy per-host preference', () => {
  const values = { model: 'A', reasoning_effort: 'low', 'fast-mode': 'on' }
  storage.set('orbit.engine.mac.Codex', JSON.stringify({ ...values, mode: 'read' }))
  assert.deepEqual(approvalDefaults('mac', 'Codex'), { mode: 'read' })
  assert.deepEqual(creationDefaults('mac', 'Codex', modern), { body: values, onConnect: {} })
  assert.deepEqual(creationDefaults('mac', 'Codex', { sessionDefaults: '1' }), {
    body: { model: 'A', reasoning_effort: 'low' },
    onConnect: { 'fast-mode': 'on' },
  })
  assert.deepEqual(creationDefaults('mac', 'Codex', {}), { body: {}, onConnect: values })
  assert.deepEqual(creationDefaults('pc', 'Codex', modern).body, {})
})

test('the latest manual combination wins even when another chat confirms later', () => {
  const earlier = engineSelection('Codex', options, {}, 'model', 'B')
  assert.deepEqual(creationDefaults('mac', 'Codex', modern).body, {})
  const latest = engineSelection('Codex', options, { 'fast-mode': 'on', mode: 'read' }, 'reasoning_effort', 'low')
  latest.confirm()
  earlier.confirm()
  rememberApproval('pc', 'Codex', 'read')
  const expected = { model: 'A', reasoning_effort: 'low', 'fast-mode': 'on' }
  assert.deepEqual(creationDefaults('pc', 'Codex', modern).body, expected)
  assert.deepEqual(creationDefaults('mac', 'Codex', modern).body, expected)
  assert.deepEqual(creationDefaults('pc', 'Antigravity', modern).body, {})
  assert.deepEqual(approvalDefaults('mac', 'Codex'), {})
  assert.deepEqual(approvalDefaults('pc', 'Codex'), { mode: 'read' })
})

test('same option, unavailable option and approvals never update engine defaults', () => {
  assert.equal(engineSelection('Codex', options, {}, 'model', 'A'), undefined)
  assert.equal(engineSelection('Codex', options, { model: 'B' }, 'model', 'B'), undefined)
  assert.equal(engineSelection('Codex', options, {}, 'model', 'other'), undefined)
  assert.equal(engineSelection('Codex', options, {}, 'mode', 'read'), undefined)
  const model = engineSelection('Codex', options, {}, 'model', 'B')
  model.confirm()
  assert.deepEqual(creationDefaults('pc', 'Codex', modern).body, {
    model: 'B',
    reasoning_effort: 'high',
    'fast-mode': 'off',
  })
  engineSelection('Codex', options.slice(0, 1), {}, 'model', 'B').confirm()
  assert.deepEqual(creationDefaults('pc', 'Codex', modern).body, { model: 'B' })
})
