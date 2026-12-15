import { lerp as lerpScalar } from 'three/src/math/MathUtils.js'
import type { Quaternion } from 'three/src/math/Quaternion.js'

export function responseTime(responsiveness: number) {
  return -(1 / 30) / Math.log1p(-responsiveness)
}

export function timeAlpha(dt: number, tau: number) {
  return tau === 0 ? 1 : -Math.expm1(-dt / tau)
}

export { lerpScalar }

export function slerpRotation(current: Quaternion, target: Quaternion, alpha: number) {
  return current.clone().slerp(target, alpha)
}
