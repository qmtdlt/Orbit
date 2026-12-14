// node --experimental-strip-types --test tests/draft-store.test.mjs
import assert from 'node:assert/strict'
import { afterEach, test } from 'node:test'
import { clearMocks, mockIPC } from '@tauri-apps/api/mocks'
import { encodedSave, flush, load, purge } from '../src/store.ts'

globalThis.window = {}
afterEach(clearMocks)

test('coalesce queued edits without overtaking a send, read or purge', async () => {
  const calls = []
  let current
  mockIPC((cmd, { action, data }) => {
    assert.equal(cmd, 'vault')
    if (action === 'write') current = data
    calls.push(action === 'write' ? JSON.parse(data).text : action)
    return action === 'read' ? current : null
  })
  const scope = 'order'
  const name = 'draft/one'
  const { promise, resolve } = Promise.withResolvers()
  const write = (text, editOnly) =>
    encodedSave(
      scope,
      name,
      async () => {
        await promise
        return { text }
      },
      () => {},
      editOnly,
    )
  const sending = write('pending', false)
  const first = write('a', true)
  const next = write('ab', true)
  const read = load(scope, name)
  const last = write('abc', true)
  const clear = purge(scope)
  const ignored = write('too late', true)
  resolve()
  await flush()
  await Promise.all([sending, first, next, last, clear, ignored])
  assert.deepEqual(await read, { text: 'ab' })
  assert.deepEqual(calls, ['pending', 'ab', 'read', 'abc', 'clear'])
})

test('retry a missing attachment with full bytes before allowing the next write', async () => {
  const calls = []
  const committed = []
  mockIPC((_, { data }) => {
    const value = JSON.parse(data)
    calls.push(value)
    if (value.blob) return 'missing-blob'
    return value.data ? JSON.stringify(['restored']) : null
  })
  const saved = encodedSave(
    'retry',
    'draft/one',
    async (reuse) => (reuse ? { blob: 'stale' } : { data: 'YQ==' }),
    (ids) => committed.push(...ids),
    false,
  )
  const next = encodedSave(
    'retry',
    'draft/one',
    async () => ({ text: 'next' }),
    () => {},
    true,
  )
  await Promise.all([saved, next])
  assert.deepEqual(calls, [{ blob: 'stale' }, { data: 'YQ==' }, { text: 'next' }])
  assert.deepEqual(committed, ['restored'])
})
