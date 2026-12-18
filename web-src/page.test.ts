import assert from 'node:assert/strict'
import test, { before } from 'node:test'

const messages = [], requests = []
let worker, now = 100
const cells = { textContent: '', replaceChildren(...nodes) { this.textContent = nodes.map(n => n.textContent).join('\n') } }
const arms = { textContent: '' }
before(async () => {
  const element = { getContext: () => ({clearRect() {}}), play() {}, readyState: 2 }
  const track = { getSettings: () => ({}), addEventListener() {}, stop() {} }
  globalThis.document = { getElementById: id => ({ arms, blendshapes: cells }[id] ?? element), createElement: () => ({}) }
  globalThis.window = { addEventListener() {}, webkit: { messageHandlers: { tracking: { postMessage: json => messages.push(JSON.parse(json)) } } } }
  globalThis.Worker = class { constructor() { worker = this } postMessage(m) { requests.push(m) } }
  Object.defineProperty(globalThis, 'navigator', { configurable: true, value: { mediaDevices: {
    enumerateDevices: async () => [{ kind: 'videoinput', label: 'camera', deviceId: '1' }],
    getUserMedia: async () => ({ getVideoTracks: () => [track], getTracks: () => [track] }),
  } } })
  globalThis.performance = { now: () => now }
  globalThis.createImageBitmap = async () => ({})
  await import('../web/main.js')
  worker.onmessage({data: {type: 'ready'}})
})

// Capture and post use the page clock, not the worker's time origin.
test('a restarted page advances the native epoch and only forwards the current camera', async () => {
  await window.vutusi.start(42)
  const respond = (i: number, seq: number) => worker.onmessage({data: {
    ...requests[i], type: 'result', seq, hasBlendshapes: true, frame: { face: {}, body: null },
    detected: { face: true, body: false },
  }})
  try {
    now = 122
    respond(0, 1)
    const first = messages.at(-1).envelope
    assert.deepEqual([first.epoch, first.seq, first.captureMs, first.postMs], [43, 1, 100, 122])
    assert.equal(first.detected.face, true)
    assert.equal(first.detected.body, false)
    assert.deepEqual(JSON.parse(first.frame), { face: {}, body: null })
    now = 200
    await window.vutusi.setCamera('camera')
    const count = messages.length
    respond(0, 2)
    assert.equal(messages.length, count)
    respond(1, 3)
    assert.ok(messages.at(-1).envelope.epoch > first.epoch)
  } finally { window.vutusi.stop() }
})

test('the visible HUD keeps filtered scores alongside the arms and clears them on loss or hide', async () => {
  const page = window.vutusi
  now += 100
  page.setOverlay(true)
  await page.start()
  try {
    page.setBlendshapes({ jawOpen: 0, browInnerUp: 0.675 })
    worker.onmessage({data: {
      ...requests.at(-1), type: 'result', seq: 1, frame: { leftHand: {} }, detected: { leftHand: true },
      landmarks: { face: [], pose: [], leftHand: [], rightHand: [] },
    }})
    assert.match(arms.textContent, /left  arm off hand on/)
    assert.equal(cells.textContent, 'browInnerUp 0.68\njawOpen 0.00')
    page.setBlendshapes({})
    assert.equal(cells.textContent, '')
    page.setBlendshapes({ jawOpen: 1 })
    page.setOverlay(false)
    page.setBlendshapes({ jawOpen: 1 })
    assert.equal(cells.textContent, '')
    assert.equal(arms.textContent, '')
  } finally { page.stop() }
})
