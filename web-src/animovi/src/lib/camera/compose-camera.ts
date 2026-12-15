import { Euler } from 'three/src/math/Euler.js'
import { Matrix4 } from 'three/src/math/Matrix4.js'
import { clamp, degToRad } from 'three/src/math/MathUtils.js'
import { Quaternion } from 'three/src/math/Quaternion.js'
import { Spherical } from 'three/src/math/Spherical.js'
import { Vector3 } from 'three/src/math/Vector3.js'
import type { AvatarMetrics } from '../avatar/rest-metrics'
import { MIN_DISTANCE, type CameraFraming } from './framing'
import { BASE_VIEW, type FollowState } from './viewpoint-follower'

export const lens = { fov: 30, near: 0.05, far: 20 }
export const polarLimits = { minPolarAngle: 0.1 * Math.PI, maxPolarAngle: 0.9 * Math.PI }
export const MAX_DISTANCE = 8
const up = new Vector3(0, 1, 0)
const lookAt = (position: Vector3, target: Vector3) =>
  new Quaternion().setFromRotationMatrix(new Matrix4().lookAt(position, target, up))

type Pose = { position: Vector3; quaternion: Quaternion }
export interface CameraBase {
  camera: Pose & { fov: number; near: number; aspect: number; projectionMatrix: Matrix4 }
  target: Vector3
  anchor: Vector3 | null
  minDistance: number
  minPolarAngle: number
  maxPolarAngle: number
}
export type RigFollow = Pick<FollowState, 'k' | 'x' | 'y'> & Partial<Pick<FollowState, 'azimuth' | 'elevation'>>

export function baseCamera(f: CameraFraming, { unit, anchor }: AvatarMetrics, aspect: number): CameraBase {
  const target = new Vector3(...f.offset).multiplyScalar(unit).add(anchor)
  const position = new Vector3()
    .setFromSphericalCoords(
      clamp(f.distance, MIN_DISTANCE, MAX_DISTANCE) * unit,
      clamp(f.polar, polarLimits.minPolarAngle, polarLimits.maxPolarAngle),
      f.azimuth,
    )
    .add(target)
  const top = lens.near * Math.tan(degToRad(lens.fov / 2)),
    right = aspect * top
  const projectionMatrix = new Matrix4().makePerspective(-right, right, top, -top, lens.near, lens.far)
  return {
    camera: { ...lens, position, quaternion: lookAt(position, target), aspect, projectionMatrix },
    anchor,
    target,
    minDistance: MIN_DISTANCE * unit,
    ...polarLimits,
  }
}

function targetNdc(base: number, delta: number) {
  return clamp(base + delta, Math.min(-0.9, base), Math.max(0.9, base))
}

export function composeCamera(
  { camera: base, anchor, target, minDistance, minPolarAngle, maxPolarAngle }: CameraBase,
  { k, x, y, azimuth = 0, elevation = 0 }: RigFollow = BASE_VIEW,
) {
  const position = base.position.clone(),
    quaternion = base.quaternion.clone(),
    C = new Quaternion()
  const camera = { position, quaternion }
  if (!anchor || (k === 1 && x === 0 && y === 0 && !azimuth && !elevation)) return { camera, C }
  position.sub(target)
  const distance = Math.max(minDistance, position.length() * k)
  if (azimuth || elevation) {
    const spherical = new Spherical().setFromVector3(position)
    const polar = clamp(spherical.phi - elevation, minPolarAngle, maxPolarAngle)
    position.setFromSphericalCoords(distance, polar, spherical.theta + azimuth).add(target)
    quaternion.copy(lookAt(position, target))
    C.setFromEuler(new Euler(spherical.phi - polar, azimuth, 0, 'YXZ'))
  } else position.setLength(distance).add(target)
  const toLocal = (pose: Pose) =>
    anchor.clone().sub(pose.position).applyQuaternion(pose.quaternion.clone().invert())
  const local = toLocal(camera),
    baseLocal = toLocal(base),
    baseDepth = -baseLocal.z
  const baseNdc = baseLocal.applyMatrix4(base.projectionMatrix)
  const tan = Math.tan(degToRad(base.fov / 2)),
    dx = (2 * x) / base.aspect,
    dy = 2 * y
  const translation = new Vector3()
  if (-local.z < base.near || baseDepth < base.near || Math.max(Math.abs(baseNdc.x), Math.abs(baseNdc.y)) > 1.2) {
    translation.set(-dx * distance * tan * base.aspect, -dy * distance * tan, 0)
  } else {
    const h = -local.z * tan
    translation.set(
      local.x - targetNdc(baseNdc.x, dx) * h * base.aspect,
      local.y - targetNdc(baseNdc.y, dy) * h,
      0,
    )
  }
  position.add(translation.applyQuaternion(quaternion))
  return { camera, C }
}
