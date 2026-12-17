import { Matrix4 } from 'three/src/math/Matrix4.js'
import { Vector3 } from 'three/src/math/Vector3.js'
import { Quaternion } from 'three/src/math/Quaternion.js'
import { blendshapeNames, type Bindings } from '../avatar/expression-router-core'
import { restMetrics, type RestPose } from '../avatar/rest-metrics'
import { DEFAULT_CAMERA_FOLLOW, followControls } from '../camera/follow-controls'
import { DEFAULT_FRAMING } from '../camera/framing'
import { restoreControls } from '../slider-control'
import type { TrackingFrame } from '../tracking/frame-buffer'
import { Engine, type DrawSettings } from './engine'

type XYZ = [number, number, number]
export type Config = { bones: string[]; bindings: Bindings } & (
  { metrics: { anchor: XYZ; unit: number } } | { rest: { pose: RestPose; world: number[] } }
)
type Settings = Extract<DrawSettings, { aspect: number }>
export type PackedSettings = Omit<Settings, 'headFront'> & { headFront?: [number, number, number, number] }

function bridge(config: Config) {
  const metrics =
    'metrics' in config
      ? { ...config.metrics, anchor: new Vector3(...config.metrics.anchor) }
      : restMetrics(config.rest.pose, new Matrix4().fromArray(config.rest.world))
  if (!metrics || !(metrics.unit > 0) || !Number.isFinite(metrics.unit)) throw new Error('Invalid avatar metrics')
  const engine = new Engine(config.bones, config.bindings, metrics)
  const { targets, capabilities } = engine.driver.expressions
  let size = 0
  const reserve = (width: number) => {
    const offset = size
    size += width
    return offset
  }
  const slots = (names: readonly string[], width: number) =>
    Object.fromEntries(names.map((n) => [n, reserve(width)]))
  const offsets = {
    bones: slots(config.bones, 4),
    expressions: reserve(targets.length),
    gaze: reserve(2),
    position: reserve(3),
    quaternion: reserve(4),
    C: reserve(4),
    detectedHead: reserve(4),
    blendshapes: slots(blendshapeNames, 1),
  }
  const packed = new Float32Array(size)
  let settings: Settings = {
    smoothing: 0.5,
    parts: { face: true, torso: true, arms: true, hands: true },
    cameraFollow: DEFAULT_CAMERA_FOLLOW,
    ...restoreControls(followControls),
    aspect: 1,
    framing: DEFAULT_FRAMING,
  }
  return {
    layout: { size, offsets, bones: config.bones, targets, capabilities, blendshapes: blendshapeNames },
    observePhone: (text: string, timestamp: number) => engine.observePhone(text, timestamp),
    recenter: () => engine.follower.recenter(),
    observe(epoch: number, seq: number, json: string, timestamp?: number) {
      const frame: TrackingFrame = JSON.parse(json)
      if (timestamp !== undefined) frame.timestamp = timestamp
      return engine.observe(epoch, seq, frame)
    },
    draw(now: number, dt: number, settingsJSON?: string) {
      if (settingsJSON) {
        const { headFront, ...next }: PackedSettings = JSON.parse(settingsJSON)
        settings = { ...next, headFront: headFront && new Quaternion(...headFront) }
      }
      const { camera, C, driver, detectedHead } = engine.draw(now, dt, settings)
      packed.fill(NaN)
      config.bones.forEach((name, i) => driver.rotations[i]?.toArray(packed, offsets.bones[name]))
      driver.expressions.weights.forEach((weight, i) => {
        packed[offsets.expressions + i] = weight ?? NaN
      })
      if (driver.expressions.gaze) {
        packed[offsets.gaze] = driver.expressions.gaze.pitch
        packed[offsets.gaze + 1] = driver.expressions.gaze.yaw
      }
      camera.position.toArray(packed, offsets.position)
      camera.quaternion.toArray(packed, offsets.quaternion)
      C.toArray(packed, offsets.C)
      detectedHead?.toArray(packed, offsets.detectedHead)
      for (const name of blendshapeNames) packed[offsets.blendshapes[name]] = driver.blendshapes[name] ?? NaN
      return packed
    },
  }
}

export type Layout = ReturnType<typeof bridge>['layout']
let host: ReturnType<typeof bridge>
export function create(configJSON: string) {
  host = bridge(JSON.parse(configJSON))
  return JSON.stringify(host.layout)
}
export const observe = (epoch: number, seq: number, frameJSON: string, timestamp?: number) =>
  host.observe(epoch, seq, frameJSON, timestamp)
export const draw = (now: number, dt: number, settingsJSON?: string) => host.draw(now, dt, settingsJSON)
export const recenter = () => host.recenter()
export const observePhone = (text: string, hostTimestampMs: number) => host.observePhone(text, hostTimestampMs)
