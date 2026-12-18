import assert from 'node:assert/strict'
import test from 'node:test'
import { ArmRelease } from './arms'

const arm = { upper: [0, 0, 0, 1], elbowFlex: 1, visibility: 1 }
const frame = (timestamp: number, leftArm: typeof arm | null) =>
  ({ timestamp, body: { torso: null, leftArm, rightArm: arm }, leftHand: null, rightHand: null }) as never

test('a lost arm is held briefly, then lowered with its hand', () => {
  const release = new ArmRelease()
  release.apply(frame(0, arm))
  const held = frame(200, null)
  release.apply(held)
  assert.equal((held as any).body.leftArm, null)
  const lowered = frame(300, null)
  release.apply(lowered)
  const { body, leftHand } = lowered as any
  // Down and outward: the T-pose's -X turned 72° about Z.
  assert.ok(Math.abs(body.leftArm.upper[2] - Math.sin(Math.PI / 5)) < 1e-9)
  assert.equal(body.leftArm.elbowFlex, 0)
  assert.deepEqual(leftHand.wrist, body.leftArm.upper)
  assert.equal(body.rightArm, arm)
})

test('no body, nothing to lower', () => {
  const f = { timestamp: 1000, body: null } as never
  new ArmRelease().apply(f)
  assert.equal((f as any).body, null)
})
