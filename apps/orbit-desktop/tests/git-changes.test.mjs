import assert from 'node:assert/strict'
import { test } from 'node:test'
import { diffRows, summarize } from '../src/gitChanges.ts'

test('a partially staged file counts once and shows both sets of edits', () => {
  const summary = summarize([
    { section: 'staged', path: 'a', added: 2, removed: 1 },
    { section: 'unstaged', path: 'a', added: 1, removed: 2 },
    { section: 'untracked', path: 'b', added: 0, removed: 0, note: '二进制' },
  ])
  assert.deepEqual(summary, { count: 2, added: 3, removed: 3, incomplete: true })
})

test('unified patch headers, code starting with signs, and line numbers stay distinct', () => {
  const { rows, numbered } = diffRows(
    '--- a/file\r\n+++ b/file\r\n@@ -7,2 +9,2 @@\n context\n--- old\n+++ new\n@@ -16 +22 @@\n-x\n+y\n',
  )
  assert.equal(numbered, true)
  assert.deepEqual(
    rows.map((r) => r.kind),
    ['meta', 'meta', 'hunk', '', 'del', 'add', 'hunk', 'del', 'add'],
  )
  assert.deepEqual(
    rows.map((r) => r.number),
    [undefined, undefined, undefined, 9, 8, 10, undefined, 16, 22],
  )
  assert.equal(rows[0].line, '--- a/file')
})

test('plain reply snippets and large patches have bounded rendering', () => {
  const snippet = diffRows('-old\n+new')
  assert.equal(snippet.numbered, false)
  assert.deepEqual(
    snippet.rows.map((r) => r.kind),
    ['del', 'add'],
  )
  const large = diffRows('+x\n'.repeat(4100))
  assert.equal(large.clipped, true)
  assert.equal(large.rows.length, 4000)
})
