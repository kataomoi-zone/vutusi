import { Euler } from 'three/src/math/Euler.js'
import { clamp } from 'three/src/math/MathUtils.js'
import { Quaternion } from 'three/src/math/Quaternion.js'
import { Vector3 } from 'three/src/math/Vector3.js'
import { lerpScalar, responseTime, slerpRotation, timeAlpha } from '../math/exponential-smoother'
import { headingLeanToQuat } from '../math/quaternion'
import type { TrackingFrame } from '../tracking/frame-buffer'
import { ExpressionRouterCore, type Bindings } from './expression-router-core'

const SPINE_YAW_GAIN = 0.5
const SPINE_YAW_CLAMP = Math.PI / 4
const rest = new Quaternion()
const fast = responseTime(0.9)
const xAxis = new Vector3(1, 0, 0)
const sides = ['left', 'right'] as const

const remainingWeight = (age: number) => clamp((1000 - age) / 500, 0, 1)

class HeldTargets<T> extends Map<string, { raw: T; time: number; filtered: T; weight: number }> {
  constructor(private interpolate: (from: T, to: T, t: number) => T) {
    super()
  }

  sample(key: string, raw: T, time: number) {
    const previous = this.get(key)
    this.set(key, {
      raw,
      time,
      filtered: previous?.weight ? previous.filtered : raw,
      weight: previous?.weight ?? 0,
    })
  }

  read(key: string, now: number, alpha: number) {
    const c = this.get(key)
    if (!c) return undefined
    const weight = lerpScalar(c.weight, 1, alpha)
    // During acquisition the sample contributes alpha of the final weighted pose.
    if (weight) c.filtered = this.interpolate(c.filtered, c.raw, alpha / weight)
    c.weight = Math.min(remainingWeight(now - c.time), weight)
    return c
  }
}

const rotation = (x: number, y: number, z: number) =>
  new Quaternion().setFromEuler(new Euler(x, y, z, 'ZYX'))

const ARMS_DOWN_ROLL = Math.PI / 2.5
const armsDown = {
  left: rotation(0, 0, ARMS_DOWN_ROLL),
  right: rotation(0, 0, -ARMS_DOWN_ROLL),
}

export interface DriverSettings {
  headFront?: Quaternion
  smoothing: number
  parts: { face: boolean; torso: boolean; arms: boolean; hands: boolean }
}

export class AvatarDriverCore {
  readonly expressions: ExpressionRouterCore
  private slots: Map<string, number>
  private raw: (Quaternion | undefined)[]
  private filtered: (Quaternion | undefined)[]
  private seesFace = false
  private pending?: TrackingFrame
  private timestamp = -Infinity
  private seq = -Infinity
  private rotations = new HeldTargets(slerpRotation)
  private values = new HeldTargets(lerpScalar)
  private scores = new HeldTargets(lerpScalar)

  /** Present bone names define the slot order for the lifetime of the rig. */
  constructor(bones: readonly string[], bindings: Bindings) {
    this.slots = new Map(bones.map((name, i) => [name, i]))
    this.raw = new Array(bones.length)
    this.filtered = new Array(bones.length)
    this.expressions = new ExpressionRouterCore(bindings)
  }

  // Only the newest detection between draws contributes samples to the filters.
  observe(frame: TrackingFrame, seq = 0, newEpoch = false) {
    if (!newEpoch && (frame.timestamp < this.timestamp || (frame.timestamp === this.timestamp && seq <= this.seq))) return
    this.pending = frame
    this.timestamp = frame.timestamp
    this.seq = seq
  }

  get detectedHead() {
    return this.seesFace ? this.rotations.get('head')!.filtered.clone() : null
  }

  private sample(f: TrackingFrame, parts: DriverSettings['parts']) {
    const { timestamp: t, body } = f
    const face = parts.face && f.face
    this.seesFace = !!face
    if (face) {
      this.rotations.sample('head', new Quaternion(...face.rotation), t)
      this.values.sample('gazeX', face.gaze.x, t)
      this.values.sample('gazeY', face.gaze.y, t)
      for (const [name, v] of Object.entries(face.blendshapes)) this.scores.sample(name, v, t)
    }
    if (parts.torso && body?.torso) this.rotations.sample('spine', new Quaternion(...body.torso), t)
    for (const side of sides) {
      const arm = parts.arms && body?.[`${side}Arm`],
        hand = parts.hands ? f[`${side}Hand`] : null
      if (arm) {
        this.rotations.sample(`${side}UpperArm`, new Quaternion(...arm.upper), t)
        this.values.sample(`${side}LowerArm`, arm.elbowFlex, t)
      }
      if (hand?.wrist) this.rotations.sample(`${side}Hand`, new Quaternion(...hand.wrist), t)
      if (hand)
        for (const [finger, { curl, spread }] of Object.entries(hand.fingers)) {
          this.values.sample(side + finger + 'Curl', curl, t)
          this.values.sample(side + finger + 'Spread', spread, t)
        }
    }
  }

  /** Consume both rotation arrays before the next draw; undefined slots receive no write. */
  update(now: number, dt: number, settings: DriverSettings, cameraOrbit = rest) {
    if (this.pending) {
      this.sample(this.pending, settings.parts)
      this.pending = undefined
    }
    if (!settings.parts.face || !remainingWeight(now - this.timestamp)) this.seesFace = false
    const headCorrection = settings.headFront && !settings.headFront.equals(rest)
      ? settings.headFront.clone().invert()
      : undefined
    const alpha = timeAlpha(dt, responseTime(clamp(1 - settings.smoothing, 0.1, 1)))
    const faceAlpha = timeAlpha(dt, fast)
    this.retarget(now, alpha, cameraOrbit, 'raw', headCorrection)
    this.retarget(now, alpha, cameraOrbit, 'filtered', headCorrection)
    const gazeAxis = (key: string) => {
      const c = this.values.read(key, now, faceAlpha)
      return c ? c.filtered * c.weight : 0
    }
    const gaze = { x: gazeAxis('gazeX'), y: gazeAxis('gazeY') }
    const blendshapes: Record<string, number> = {}
    for (const key of this.scores.keys()) {
      const c = this.scores.read(key, now, faceAlpha)!
      if (c.weight) blendshapes[key] = c.weight * c.filtered
    }
    const expressions = this.expressions.update(this.values.get('gazeX')?.weight ? { blendshapes, gaze } : null)
    return { raw: this.raw, rotations: this.filtered, expressions, blendshapes }
  }

  private retarget(now: number, alpha: number, orbit: Quaternion, mode: 'raw' | 'filtered', headCorrection?: Quaternion) {
    const target = <T,>(targets: HeldTargets<T>, key: string) => {
      const c = mode === 'raw' ? targets.get(key) : targets.read(key, now, alpha)
      return c && { value: c[mode], weight: mode === 'raw' ? remainingWeight(now - c.time) : c.weight }
    }
    const scalar = (key: string) => {
      const c = target(this.values, key)
      return c && c.value * c.weight
    }
    const write = (key: string, local: Quaternion) => {
      const slot = this.slots.get(key)
      if (slot === undefined) return rest
      this[mode][slot] = local
      return local
    }
    const world = (key: string, parent: Quaternion, fallback: Quaternion, maxWeight = 1) => {
      const c = target(this.rotations, key)
      const weight = Math.min(c?.weight ?? 0, maxWeight)
      const value = c && key === 'head' && headCorrection ? headCorrection.clone().multiply(c.value) : c?.value
      const desired = value ? orbit.clone().multiply(value).slerp(fallback, 1 - weight) : fallback
      const local = write(key, parent.clone().invert().multiply(desired))
      return { rotation: parent.clone().multiply(local), weight }
    }
    const torso = target(this.rotations, 'spine')
    let spine = rest
    if (torso) {
      const axis = xAxis.clone().applyQuaternion(torso.value).applyQuaternion(orbit)
      const yaw = clamp(
        Math.atan2(-axis.z, axis.x) * SPINE_YAW_GAIN,
        -SPINE_YAW_CLAMP,
        SPINE_YAW_CLAMP,
      )
      const lean = Math.atan2(axis.y, Math.hypot(axis.x, axis.z))
      const target = new Quaternion(...headingLeanToQuat(yaw, lean))
      spine = write('spine', target.slerp(rest, 1 - torso.weight))
    }
    world('head', spine, rest)
    for (const side of sides) {
      const sign = side === 'left' ? 1 : -1
      const upper = world(`${side}UpperArm`, spine, armsDown[side])
      const elbow = `${side}LowerArm` as const
      const flex = scalar(elbow)
      const lower = flex === undefined ? rest : write(elbow, rotation(0, -sign * flex, 0))
      const forearm = upper.rotation.multiply(lower)
      world(`${side}Hand`, forearm, forearm, upper.weight)
      for (const [finger, bone] of [
        ['thumb', 'Thumb'], ['index', 'Index'], ['middle', 'Middle'], ['ring', 'Ring'], ['pinky', 'Little'],
      ] as const) {
        const curl = scalar(side + finger + 'Curl')
        if (curl === undefined) continue
        const spread = scalar(side + finger + 'Spread')!
        const joints = finger === 'thumb'
          ? (['Metacarpal', 'Proximal', 'Distal'] as const)
          : (['Proximal', 'Intermediate', 'Distal'] as const)
        for (const [i, joint] of joints.entries())
          write(`${side}${bone}${joint}`, rotation(
            0, i === 0 ? (sign * spread * Math.PI) / 6 : 0, sign * curl * Math.PI * (i === 2 ? 0.4 : 0.5),
          ))
      }
    }
  }
}
