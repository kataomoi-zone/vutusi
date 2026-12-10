import { Euler } from 'three/src/math/Euler.js'
import { Quaternion } from 'three/src/math/Quaternion.js'
import { clamp, DEG2RAD } from 'three/src/math/MathUtils.js'
import { blendshapeNames } from '../avatar/expression-router-core'
import type { TrackingFrame } from './frame-buffer'

const names = new Set([...blendshapeNames, 'tongueOut'])
const decimal = /^[+-]?(?:\d+(?:\.\d*)?|\.\d+)(?:e[+-]?\d+)?$/i

function vector(field: string, prefix: string, length: number) {
  if (!field.startsWith(prefix)) return null
  const components = field.slice(prefix.length).split(',')
  if (components.length !== length || !components.every((n) => decimal.test(n))) return null
  const values = components.map(Number)
  return values.every(Number.isFinite) ? values : null
}

export function parsePhoneFace(text: string): TrackingFrame['face'] {
  if (typeof text !== 'string' || text.length > 65507 || !text.endsWith('|')) return null
  const fields = text.slice(0, -1).split('|')
  if (fields.length < 4) return null
  const head = vector(fields.at(-3)!, '=head#', 6)
  const right = vector(fields.at(-2)!, 'rightEye#', 3)
  const left = vector(fields.at(-1)!, 'leftEye#', 3)
  if (!head || !right || !left) return null
  const blendshapes: Record<string, number> = {}
  for (const field of fields.slice(0, -3)) {
    const match = /^([a-zA-Z_]+)[&-](\d+(?:\.\d+)?)$/.exec(field)
    if (!match) return null
    const name = match[1].replace(/_L$/, 'Left').replace(/_R$/, 'Right')
    const score = Number(match[2]) / 100
    if (!names.has(name) || name in blendshapes || score > 1) return null
    blendshapes[name] = score
  }
  // Unity applies Z, then X, then Y. Unmirroring flips yaw/roll, and solverAxes flips pitch/roll.
  const rotation = new Quaternion().setFromEuler(
    new Euler(-head[0] * DEG2RAD, -head[1] * DEG2RAD, head[2] * DEG2RAD, 'YXZ'),
  )
  // Bone and preset lookAt read one shared gaze, not eyeLook weights. Keep the weights for custom-only rigs.
  const meanGaze = (axis: number, range: number) => clamp(-(left[axis] + right[axis]) / 2 / range, -1, 1)
  const gaze = { x: meanGaze(1, 19), y: meanGaze(0, 13) }
  return { rotation: rotation.toArray(), gaze, blendshapes }
}

export type FaceSample = Pick<TrackingFrame, 'face' | 'timestamp'>

export function selectFace(now: number, webcam?: FaceSample, phone?: FaceSample) {
  return phone && now >= phone.timestamp && now - phone.timestamp <= 500 ? phone : webcam
}
