import assert from 'node:assert/strict'
import { test } from 'node:test'
import { clientKind, computerKind, knownDeviceKind } from '../src/deviceKind.ts'

test('workspace device icons prefer the platform over legacy names', () => {
  assert.equal(computerKind('linux', 'Win'), 'linux')
  assert.equal(computerKind('darwin', '电脑'), 'mac')
  assert.equal(clientKind('androidTablet', 'iPad'), 'androidTablet')
  assert.equal(clientKind(undefined, 'Orbit · Windows'), 'windows')
  assert.equal(clientKind(undefined, 'DT1901A'), 'android')
  assert.equal(clientKind(undefined, '我的 iPhone'), 'iphone')
  assert.equal(clientKind('future', 'Machine'), 'client')
  assert.equal(computerKind(undefined, '电脑'), 'computer')
  assert.equal(knownDeviceKind('toString'), undefined)
})
