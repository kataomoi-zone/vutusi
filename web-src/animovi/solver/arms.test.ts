// Which arms the solvers trust. Run with scripts/test-web.sh.
import assert from 'node:assert/strict'
import { test } from 'node:test'
import { solveHolistic } from './holistic-solver'

type Point = [x: number, y: number, z: number]

// A subject facing the camera, in MediaPipe's normalized frame (y down, z away from
// the camera). Only the left arm (11, 13, 15) varies; the right one hangs down.
function landmarks(elbow: Point, wrist: Point, hand: 'hand' | 'no hand') {
  const at = ([x, y, z]: Point) => ({ x, y, z, visibility: 1 })
  const pose = Array.from({ length: 33 }, () => at([0.5, 0.5, 0]))
  pose[11] = at([0.65, 0.6, 0])
  pose[12] = at([0.35, 0.6, 0])
  // MediaPipe reads an elbow below the image as not visible.
  pose[13] = { ...at(elbow), visibility: elbow[1] > 1 ? 0.1 : 1 }
  pose[14] = at([0.3, 0.8, 0])
  pose[15] = at(wrist)
  pose[16] = at([0.3, 0.95, 0])
  const leftHand = hand === 'hand' ? Array.from({ length: 21 }, (_, i) => ({ x: wrist[0], y: wrist[1] - i * 0.005, z: 0 })) : []
  return { face: [], pose, leftHand, rightHand: [] }
}

const leftArm = (elbow: Point, wrist: Point, hand: 'hand' | 'no hand' = 'hand') =>
  solveHolistic(landmarks(elbow, wrist, hand)).pose?.leftArm ?? null

test('an arm with its hand in view follows the camera', () => {
  // Hanging at the side.
  assert.notEqual(leftArm([0.7, 0.85, 0], [0.7, 0.95, -0.05]), null)
  // Hands clasped behind the head: elbow out and up, wrist behind the head.
  assert.notEqual(leftArm([0.85, 0.4, 0.05], [0.55, 0.3, 0.15]), null)
  // Hand raised to the face, with the elbow below the image.
  assert.notEqual(leftArm([0.7, 1.2, -0.1], [0.55, 0.7, -0.2]), null)
})

test('an arm without its hand is left out', () => {
  // The pose model's wrist on the shoulder, as when the hands rest on a keyboard.
  assert.equal(leftArm([0.7, 0.62, 0], [0.72, 0.6, 0], 'no hand'), null)
})

test('an upper arm reaching straight back is left out', () => {
  assert.equal(leftArm([0.66, 0.61, 0.25], [0.66, 0.62, 0.45]), null)
})
