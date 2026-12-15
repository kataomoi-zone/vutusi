import { solverAxes, type Observation } from '../estimation/observation'
// Turbopack treats the worker as browser code and folds three’s typeof window guard to true.
// Import only the math modules so worker startup never reads window.__THREE__.
import { Quaternion } from 'three/src/math/Quaternion.js'
import { Vector3 } from 'three/src/math/Vector3.js'
import { headingLeanToQuat, rotationFromTwoPairs } from '../math/quaternion'
import { sub, type Vector3 as Point } from '../math/vector'
import { solveHand, type HandSide } from './hand-solver'

const direction = (a: Point, b: Point) => new Vector3().copy(solverAxes(sub(b, a))).normalize()

const MAX_BACKWARD_Z = Math.sin(Math.PI / 3)

function arm(pose: Observation['pose'], handWrist: Point | undefined, side: HandSide) {
  const i = side === 'left' ? 11 : 12
  const shoulder = pose[i],
    elbow = pose[i + 2],
    wrist = pose[i + 4]
  if (!shoulder || !elbow || !wrist || !handWrist) return null
  const upperAxis = direction(shoulder, elbow)
  if (upperAxis.z > MAX_BACKWARD_Z) return null
  // Hand depth is relative to the wrist, not to the body.
  const forearmAxis = direction(elbow, { x: handWrist.x, y: handWrist.y, z: wrist.z })
  if (!upperAxis.lengthSq() || !forearmAxis.lengthSq()) return null
  const sign = side === 'left' ? -1 : 1
  const rest = new Vector3(sign, 0, 0)
  const hinge = new Vector3().crossVectors(upperAxis, forearmAxis)
  // A nearly straight or folded elbow does not give a reliable upper-arm twist.
  const upper =
    hinge.length() < 0.01
      ? new Quaternion().setFromUnitVectors(rest, upperAxis).toArray()
      : rotationFromTwoPairs(rest, { x: 0, y: sign, z: 0 }, upperAxis, hinge.normalize())
  return { upper, elbowFlex: Math.min(2.6, upperAxis.angleTo(forearmAxis)), visibility: shoulder.visibility! }
}

function trackedTorso(heading: number, lean: number) {
  return Math.abs(lean) > 0.5 || Math.abs(heading) >= Math.PI / 2 ? null : headingLeanToQuat(heading, lean)
}

function torso(dx: number, dy: number, poseWorld: Observation['poseWorld']) {
  const left = poseWorld[11], right = poseWorld[12]
  if (!left || !right) return trackedTorso(0, Math.atan2(dy, Math.abs(dx)))

  const line = sub(left, right)
  const heading = Math.atan2(line.z, line.x)
  const worldLean = Math.atan2(line.y, Math.hypot(line.x, line.z))
  const cosHeading = Math.cos(heading)
  const imageLean = Math.atan2(dy * Math.abs(cosHeading), Math.abs(dx))
  const span = Math.hypot(dx, dy)
  // Near profile or when the cues disagree on shoulder order, the image slope is unreliable.
  const weight = span ? Math.max(0, cosHeading * dx / span) ** 2 : 0
  return trackedTorso(heading, weight * imageLean + (1 - weight) * worldLean)
}

function body({ pose, poseWorld, leftHand, rightHand }: Observation) {
  const left = pose[11],
    right = pose[12]
  if ((left?.visibility ?? 0) < 0.5 || (right?.visibility ?? 0) < 0.5) return null
  return {
    torso: torso(left.x - right.x, right.y - left.y, poseWorld),
    leftArm: arm(pose, leftHand[0], 'left'),
    rightArm: arm(pose, rightHand[0], 'right'),
  }
}

function hand(points: Observation['leftHand'], side: HandSide) {
  if (points.length < 21) return null
  const { wristFrame, ...fingers } = solveHand(points, side)!
  const wrist =
    wristFrame &&
    rotationFromTwoPairs(
      { x: side === 'left' ? -1 : 1, y: 0, z: 0 },
      { x: 0, y: -1, z: 0 },
      wristFrame.handAxis,
      wristFrame.palmNormal,
    )
  return { fingers, wrist }
}

export function solveBodyFrame(obs: Observation) {
  return {
    body: body(obs),
    leftHand: hand(obs.leftHand, 'left'),
    rightHand: hand(obs.rightHand, 'right'),
  }
}

export type BodyFrame = ReturnType<typeof solveBodyFrame>
