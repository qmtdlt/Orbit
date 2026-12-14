// node --experimental-strip-types --test tests/outgoing.test.mjs
import assert from 'node:assert/strict'
import { test } from 'node:test'
import { emptyFirstSession, promptSettings, resolveEdit } from '../src/outgoing.ts'

test('a queued choice and its successor each keep the settings visible at submission', () => {
  const options = [
    { configId: 'model', currentValue: 'X', options: [{ value: 'X' }, { value: 'Y' }] },
    { configId: 'mode', currentValue: 'read', options: [{ value: 'read' }, { value: 'prompt' }] },
    { configId: 'collaboration_mode', currentValue: 'plan', options: [{ value: 'plan' }] },
  ]
  const selected = { mode: 'prompt' }
  const b = promptSettings('queue', selected, options, false)
  const c = promptSettings('queue', {}, options, true)
  assert.deepEqual(promptSettings('queue', {}, options, false), {})
  assert.deepEqual(promptSettings('steer', {}, options, true), {})
  options[0].currentValue = 'Y'
  selected.mode = 'read'
  assert.deepEqual(b, { model: 'X', mode: 'prompt' })
  assert.deepEqual(c, { model: 'X', mode: 'read' })
  assert.deepEqual(promptSettings('queue', {}, undefined, true, c), c)
})

test('reconciling an interrupted take-back only drops an unchanged backup', () => {
  for (const state of [{ outbox: [{ id: 'B' }] }, { receipts: { B: 'done' } }]) {
    assert.equal(resolveEdit(state, 'B', false), 'discard-copy')
    assert.equal(resolveEdit(state, 'B', true), 'keep-edits')
    assert.equal(resolveEdit(state, 'B', undefined), 'keep-edits')
  }
  assert.equal(resolveEdit({ receipts: {} }, 'B', false), 'removed')
})

test('only an empty session with a verified saved queue may move its first draft', () => {
  const empty = { state: 'available', outboxVersion: 'saved.1', receipts: {} }
  assert.equal(emptyFirstSession(empty, [], undefined, []), true)
  for (const delta of [
    { outboxVersion: undefined },
    { state: 'occupied' },
    { outbox: [{ id: 'A', failed: true }] },
    { receipts: { A: 'done' } },
  ])
    assert.equal(emptyFirstSession({ ...empty, ...delta }, [], undefined, []), false)
  assert.equal(emptyFirstSession(empty, [{ requestId: 'A' }], undefined, []), false)
  assert.equal(emptyFirstSession(empty, [], 'A', []), false)
  assert.equal(emptyFirstSession(empty, [], undefined, [{ role: 'user' }]), false)
})
