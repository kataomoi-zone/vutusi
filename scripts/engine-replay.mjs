import assert from 'node:assert/strict'
import { execFileSync } from 'node:child_process'
import { readFileSync } from 'node:fs'
import { runInNewContext } from 'node:vm'

const engine = runInNewContext(readFileSync(new URL('../web/engine.js', import.meta.url), 'utf8') + ';Animovi')
const config = { bones: ['head', 'leftUpperArm'], bindings: { presets: ['aa'], customs: ['BrowInnerUp'], lookAt: 'bone' },
  metrics: { anchor: [0, 1, 0], unit: 0.5 } }
const { offsets } = JSON.parse(engine.create(JSON.stringify(config)))
const events = []
// Detection numbers only: animovi 0a19e47, test.json samples 0, 30 and 60 through trackingFrameFromDetection.
const frames = JSON.parse(readFileSync(new URL('../Tests/Fixtures/tracking-frames.json', import.meta.url)))
function observe(epoch, seq, time, sample) {
  const frame = JSON.stringify(frames[sample])
  events.push({ epoch, seq, time, frame })
  engine.observe(epoch, seq, frame, time)
}
const hostSettings = {
  framing: { azimuth: 0.75, polar: 1.1, distance: 2.5, offset: [0.1, -0.3, 0.2] }, aspect: 1280 / 720,
  smoothing: 0.5, parts: { face: true, torso: true, arms: true, hands: true },
  headFront: [0, 0, 0, 1],
}
function draw(time, dt, follow) {
  const settings = follow && { ...hostSettings, ...follow }
  const expected = Array.from(engine.draw(time, dt, JSON.stringify(settings)))
  events.push({ time, dt, framing: settings?.framing, follow, expected })
  return expected.slice(offsets.position, offsets.quaternion + 4)
}
draw(10000, 1 / 30)
observe(1, 0, 10005, 0)
observe(1, 1, 10020, 1)
draw(10033, 0.033)
draw(10067, 0.034)
draw(10770, 0.1)
draw(11020, 0.1)
draw(11053, 0.033)
observe(2, 0, 11060, 2)
observe(1, 2, 11065, 1)
const base = draw(11086, 0.033, { cameraFollow: 'off', positionSmoothing: 0, angleSmoothing: 0 })
const constants = execFileSync('scripts/esbuild.sh', ['--format=iife', '--global-name=Camera'], { input: `
  export { DEFAULT_CAMERA_FOLLOW, cameraFollowModes, followControls } from './web-src/animovi/src/lib/camera/follow-controls'
  export { DEFAULT_FRAMING, MIN_DISTANCE } from './web-src/animovi/src/lib/camera/framing'
  export { MAX_DISTANCE, polarLimits, lens } from './web-src/animovi/src/lib/camera/compose-camera'
` })
const camera = runInNewContext(constants + ';Camera')
const smoothing = Object.fromEntries(camera.followControls.map(c => [c.key, c.initial]))
let time = 11086, epoch = 2
for (const cameraFollow of camera.cameraFollowModes.filter(mode => mode !== 'off')) {
  epoch++
  let seq = 0
  for (const [neutral, moved] of [[0, 1], [1, 2]]) {
    for (let i = 0; i < 15; i++) observe(epoch, seq++, time += 33, neutral)
    observe(epoch, seq++, time += 33, moved)
    const pose = draw(time, 0.033, { ...smoothing, cameraFollow })
    const movedFromBase = pose.map((value, i) => Math.abs(value - base[i]) > 1e-5)
    assert.ok(movedFromBase.slice(0, 3).some(Boolean))
    assert.equal(movedFromBase.slice(3).some(Boolean), cameraFollow === 'position-and-angle')
    engine.recenter()
    events.push({ time, recenter: true })
    assert.deepEqual(draw(time += 33, 0.033), base)
  }
}
process.stdout.write(JSON.stringify({ config: JSON.stringify(config), events, camera }))
