import assert from 'node:assert/strict'
import { test } from 'node:test'
import { promptList } from '../src/promptList.ts'

test('only titles and text travel, preserving order, duplicates and whitespace', () => {
  const source = [
    { id: 'manual', title: '先分析', text: ' 例子\n' },
    { id: 'other', title: '先分析', text: '另一条' },
  ]
  const copy = promptList(source)
  source[1].text = '已编辑'
  assert.deepEqual(copy, [
    { title: '先分析', text: ' 例子\n' },
    { title: '先分析', text: '另一条' },
  ])
  assert.deepEqual(promptList([]), [])
})

test('validate the whole list and measure decoded UTF-8 bytes', () => {
  const valid = { title: 'A', text: 'B' }
  for (const invalid of [undefined, {}, [valid, null], [{ title: ' ', text: 'B' }], [{ title: 'A', text: 1 }]])
    assert.throws(() => promptList(invalid))
  assert.equal(promptList(Array(1000).fill(valid)).length, 1000)
  assert.throws(() => promptList(Array(1001).fill(valid)))
  const exact = { title: '好', text: 'x'.repeat(512 * 1024 - 3) }
  assert.deepEqual(promptList([exact]), [exact])
  assert.throws(() => promptList([exact, valid]))
})
