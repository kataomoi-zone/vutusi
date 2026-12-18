import assert from 'node:assert/strict'
import test from 'node:test'
import { isUpright } from './face-guard'

const about = (axis: 'x' | 'y' | 'z', degrees: number) => {
  const half = (degrees * Math.PI) / 360
  return [axis === 'x' ? Math.sin(half) : 0, axis === 'y' ? Math.sin(half) : 0, axis === 'z' ? Math.sin(half) : 0, Math.cos(half)]
}

test('a turned, nodding or tilted head is upright', () => {
  for (const q of [about('y', 80), about('x', -75), about('z', 85), about('y', 180)]) assert.equal(isUpright(q), true)
})

test('a head rolled or pitched past 90° is a misread', () => {
  for (const q of [about('z', 179), about('z', -95), about('x', 120)]) assert.equal(isUpright(q), false)
})
