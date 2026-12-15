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
  for (let timestamp = 1; timestamp <= 4; timestamp++) {
    await self.onmessage({ data: { timestamp, bitmap: { close() {} } } })
  }
  assert.deepEqual(messages.slice(1).map(m => m.type), ['error', 'error', 'ready', 'result'])
  assert.equal(messages[3].delegate, 'GPU')
  assert.match(messages[3].reason, /CPU unavailable/)
  assert.deepEqual(messages[4].blendshapes, { jawOpen: 0.25 })
  assert.deepEqual(messages[4].faceMetrics, {})
  assert.deepEqual(messages[4].result, { face: null, pose: null, leftHand: null, rightHand: null })
})
