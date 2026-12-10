import assert from 'node:assert/strict'
import test from 'node:test'
import { nextDelegate, type DelegateState, type Outcome } from './delegate'

function delegates(...outcomes: Outcome[]) {
  let state: DelegateState = { delegate: 'CPU', failures: 0 }
  return outcomes.map(outcome => (state = nextDelegate(state, outcome)).delegate)
}

test('a CPU init failure selects GPU without retrying CPU', () => {
  assert.deepEqual(delegates('initError', 'initError'), ['GPU', 'GPU'])
})

test('three failed detections from startup select GPU', () => {
  assert.deepEqual(delegates('detectError', 'detectError', 'detectError', 'detectError'), ['CPU', 'CPU', 'GPU', 'GPU'])
})

test('a successful detection breaks the streak', () => {
  assert.deepEqual(delegates('detectError', 'detectError', 'success', 'detectError', 'detectError', 'detectError'),
    ['CPU', 'CPU', 'CPU', 'CPU', 'CPU', 'GPU'])
})
