// node --experimental-strip-types --test tests/slash-commands.test.mjs
import assert from 'node:assert/strict'
import { test } from 'node:test'
import { availableCommands, commandIssue, parseCommand } from '../src/slashCommands.ts'

test('only complete leading tokens are commands', () => {
  for (const line of [
    '/Users/me',
    '/plan/next',
    '/btw.md',
    '/$review',
    '/review-branch',
    '说明 /goal',
    ' /goals',
  ]) {
    assert.equal(parseCommand(line), undefined)
  }
  assert.equal(parseCommand(' /BTw\n为什么这样做？').text, '为什么这样做？')
  assert.equal(parseCommand('/goal pause').control, 'pause')
  assert.equal(parseCommand('/goal pause after an hour').control, undefined)
  assert.equal(parseCommand('/plan clear').control, undefined)
})

test('the negotiated list replaces suggestions and hides unrelated commands', () => {
  assert.ok(availableCommands('Codex').includes('review'))
  assert.ok(!availableCommands('Antigravity').includes('status'))
  assert.deepEqual(availableCommands('Codex', []), [])
  assert.deepEqual(availableCommands('Codex', ['logout', 'compact', 'compact']), ['compact'])
})

test('commands cannot silently discard user input', () => {
  const error = (line, files = false, agent = 'Codex') => commandIssue(parseCommand(line), agent, files)
  assert.ok(error('/compact 保留决策'))
  assert.equal(error('/compact 保留决策', false, 'Antigravity'), undefined)
  assert.ok(error('/status 其他'))
  assert.ok(error('/goal clear', false, 'Antigravity'))
  for (const line of ['/btw question', '/compact', '/goal 任务', '/status', '/plan', '/review']) {
    assert.ok(error(line, true))
  }
  assert.equal(error('/plan 根据截图讨论', true), undefined)
})
