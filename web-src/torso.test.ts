import assert from 'node:assert/strict'
import test from 'node:test'
import { headingLeanToQuat } from './animovi/src/lib/math/quaternion'
import { reshapeTorso } from './torso'

const close = (actual: number[], expected: number[]) =>
  actual.forEach((v, i) => assert.ok(Math.abs(v - expected[i]) < 1e-9, `${actual} != ${expected}`))

test('the turn doubles and the lean halves', () => {
  close(reshapeTorso(headingLeanToQuat(0.2, -0.3)), headingLeanToQuat(0.4, -0.15))
  close(reshapeTorso(headingLeanToQuat(-0.5, 0.4)), headingLeanToQuat(-1, 0.2))
})

test('the turn stops at a quarter turn', () => {
  close(reshapeTorso(headingLeanToQuat(1.2, 0)), headingLeanToQuat(Math.PI / 2, 0))
})
