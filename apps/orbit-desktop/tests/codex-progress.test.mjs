import assert from 'node:assert/strict'
import { test } from 'node:test'
import { CodexProgressTiming } from '../src/codexProgress.ts'

const working = { phase: 'working', turnId: 1 }
const command = { id: 'a', title: 'git diff', kind: 'execute', status: 'in_progress' }
const done = { ...command, status: 'completed', beforeMessageId: 'r' }

test('short operations share a readable headline without replaying completed steps', () => {
  const timing = new CodexProgressTiming()
  const waiting = { ...working, phase: 'answering', text: '收到' }
  timing.receive(waiting, 0)
  timing.receive({ ...waiting, activity: [command] }, 1360)
  timing.receive({ ...waiting, activity: [done] }, 1460)
  assert.equal(timing.shown.label, '正在处理…')
  assert.equal(timing.deadline, 2000)
  timing.advance(2000)
  assert.equal(timing.shown.label, '已运行 git diff')
  timing.receive({ ...waiting, activity: [{ ...done }] }, 3000)
  assert.equal(timing.deadline, 4000)
  timing.advance(4000)
  assert.equal(timing.shown.label, '正在处理…')
  assert.equal(timing.deadline, undefined)
})

test('reply text extends the deadline and silence returns to processing without another snapshot', () => {
  const timing = new CodexProgressTiming()
  timing.receive({ ...working, phase: 'thinking' }, 0)
  assert.equal(timing.shown.label, '正在思考…')
  const reply = { ...working, phase: 'answering', messageId: 'r', text: '收到' }
  timing.receive(reply, 3000)
  timing.receive({ ...reply, text: '收到消息' }, 4000)
  timing.advance(5000)
  assert.equal(timing.shown.label, '正在回复…')
  assert.equal(timing.deadline, 6000)
  timing.advance(6000)
  assert.equal(timing.shown.label, '正在处理…')
  timing.receive({ phase: 'idle' }, 6100)
  assert.equal(timing.shown, undefined)
  assert.equal(timing.deadline, undefined)
})

test('a quick command after silence cannot flash or survive a turn change', () => {
  const timing = new CodexProgressTiming()
  timing.receive(working, 0)
  timing.receive({ ...working, activity: [command] }, 11000)
  assert.equal(timing.shown.label, '正在处理…')
  assert.equal(timing.deadline, 11200)
  timing.receive({ ...working, activity: [done] }, 11100)
  assert.equal(timing.shown.label, '已运行 git diff')
  timing.receive({ phase: 'thinking', turnId: 2 }, 11200)
  assert.equal(timing.shown.label, '正在思考…')
})

test('longer tools appear after the delay and urgent states interrupt immediately', () => {
  const timing = new CodexProgressTiming()
  timing.receive(working, 0)
  timing.receive({ ...working, activity: [command] }, 3000)
  timing.advance(3200)
  assert.equal(timing.shown.label, '正在运行 git diff')
  timing.receive({ ...working, activity: [{ ...command, status: 'paused' }] }, 3300)
  assert.equal(timing.shown.motion, 'paused')
  assert.equal(timing.deadline, undefined)
  timing.receive({ ...working, compaction: 'in_progress' }, 3400)
  assert.equal(timing.shown.motion, 'compact')
  timing.receive(undefined, 3500)
  timing.advance(5200)
  assert.equal(timing.shown, undefined)
})
