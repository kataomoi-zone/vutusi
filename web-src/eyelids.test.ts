import assert from 'node:assert/strict'
import test from 'node:test'
import { Eyelids } from './eyelids'

const run = (scores: number[]) => {
  const lids = new Eyelids()
  return scores.map((s) => {
    const b = { eyeBlinkLeft: s }
    lids.apply(b)
    return b.eyeBlinkLeft
  })
}

test('noise around an open eye keeps it open', () => {
  assert.deepEqual(run([0.1, 0.34, 0.31, 0.37, 0.2]), [0.3, 0.3, 0.3, 0.3, 0.3])
})

test('a blink steps through half shut and back', () => {
  assert.deepEqual(run([0.1, 0.4, 0.8, 0.44, 0.4, 0.1]), [0.3, 0.4, 0.5, 0.5, 0.4, 0.3])
})

test('a fast blink jumps straight to shut', () => {
  assert.deepEqual(run([0.1, 0.9, 0.05]), [0.3, 0.5, 0.3])
})
