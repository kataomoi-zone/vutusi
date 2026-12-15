import assert from 'node:assert/strict'
import test from 'node:test'

test('the worker recreates the loader for GPU and resumes posting solver results and scores', async () => {
  const { promise: started, resolve } = Promise.withResolvers<void>()
  const messages = []
  globalThis.self = {
    postMessage(message) {
      messages.push(message)
      resolve()
    },
  }
  globalThis.fetch = async () => new Response('self.ModuleFactory = {}')
  await import('./worker')
  await started
  assert.equal(messages.at(-1).delegate, 'CPU')
  for (let timestamp = 1; timestamp <= 5; timestamp++) {
    await self.onmessage({ data: { captureMs: timestamp, epoch: 7, bitmap: { width: 640, height: 480, close() {} } } })
  }
  assert.deepEqual(messages.slice(1).map(m => m.type), ['result', 'error', 'error', 'ready', 'result'])
  assert.equal(messages[4].delegate, 'GPU')
  assert.match(messages[4].reason, /CPU unavailable/)
  const results = messages.filter(m => m.type === 'result')
  assert.deepEqual(results.map(m => [m.epoch, m.seq, m.captureMs]), [[7, 1, 1], [7, 2, 5]])
  assert.equal(results[1].hasBlendshapes, true)
  assert.deepEqual(results[1].frame, { timestamp: 5, source: { width: 640, height: 480 }, face: null,
    placement: null, body: null, leftHand: null, rightHand: null, view: null })
})
