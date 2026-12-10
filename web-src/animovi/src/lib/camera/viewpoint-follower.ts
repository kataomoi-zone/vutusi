import { clamp } from 'three/src/math/MathUtils.js'
import { timeAlpha, lerpScalar } from '../math/exponential-smoother'
import { estimators } from '../estimation'
import type { PlacementEstimator, PlacementSample } from '../estimation/placement'
import type { ViewpointEstimator, ViewSample } from '../estimation/viewpoint'
import type { FollowSmoothing } from './follow-controls'

export interface FollowState {
  k: number
  x: number
  y: number
  azimuth: number
  elevation: number
  confidence: number
}
export const BASE_VIEW: Readonly<FollowState> = {
  k: 1,
  x: 0,
  y: 0,
  azimuth: 0,
  elevation: 0,
  confidence: 0,
}

class Neutral<T> {
  private samples: T[] = []
  private previous?: PlacementSample['anchor']
  value?: T

  constructor(private average: (mean: (get: (s: T) => number) => number) => T) {}

  observe(anchor: PlacementSample['anchor'] | undefined, sample: T | null) {
    if (this.value) return this.value
    if (
      !anchor ||
      !sample ||
      (this.previous && Math.hypot(anchor.x - this.previous.x, anchor.y - this.previous.y) >= 0.02)
    )
      this.samples.length = 0
    this.previous = anchor
    if (!anchor || !sample) return
    this.samples.push(sample)
    if (this.samples.length === 15) {
      this.value = this.average(
        (get) => this.samples.reduce((sum, s) => sum + get(s), 0) / this.samples.length,
      )
      this.samples.length = 0
    }
    return this.value
  }
  reset() {
    this.samples.length = 0
    this.previous = undefined
    this.value = undefined
  }
}

class Loss {
  private last = -Infinity
  strength = 1
  valid(timestamp: number) {
    this.last = timestamp
    this.strength = 1
  }
  alpha(now: number, dt: number, tau: number) {
    const strength = clamp((2500 - (now - this.last)) / 1000, 0, 1)
    const alpha = strength === 1 ? timeAlpha(dt, tau) : 1 - strength / (this.strength || 1)
    this.strength = strength
    return alpha
  }
}

export class ViewpointFollower {
  private epoch?: number
  private position = new Neutral<PlacementSample>((mean) => ({
    anchor: { x: mean((s) => s.anchor.x), y: mean((s) => s.anchor.y) },
    scale: mean((s) => s.scale),
  }))
  private view = new Neutral<ViewSample>((mean) => ({
    shoulderToFaceX: mean((s) => s.shoulderToFaceX),
    shoulderToFaceY: mean((s) => s.shoulderToFaceY),
    shoulderDepthRatio: mean((s) => s.shoulderDepthRatio),
    shoulderWidth: mean((s) => s.shoulderWidth),
    shoulderVisibility: mean((s) => s.shoulderVisibility),
  }))
  private positionLoss = new Loss()
  private angleLoss = new Loss()
  private confident = false
  private target = { ...BASE_VIEW }
  private state = { ...BASE_VIEW }

  constructor(
    private placement: PlacementEstimator = estimators.placement,
    private viewpoint: ViewpointEstimator = estimators.viewpoint,
  ) {}
  get ready() {
    return !!this.position.value
  }
  get angleReady() {
    return !!this.view.value
  }

  recenter() {
    this.position.reset()
    this.view.reset()
    this.positionLoss.valid(-Infinity)
    this.angleLoss.valid(-Infinity)
    this.confident = false
    Object.assign(this.state, BASE_VIEW)
    Object.assign(this.target, BASE_VIEW)
  }

  observe(
    epoch: number,
    timestamp: number,
    sample: PlacementSample | null,
    view: ViewSample | null = null,
  ) {
    if (epoch !== this.epoch) {
      this.recenter()
      this.epoch = epoch
    }
    const position = this.position.observe(sample?.anchor, sample)
    if (sample && position) {
      const { offset, distanceRatio } = this.placement.relativeTo(position, sample)
      Object.assign(this.target, offset, { k: clamp(1 / distanceRatio, 0.4, 2.5) })
      this.positionLoss.valid(timestamp)
    }
    const neutral = this.view.observe(
      sample?.anchor,
      view && view.shoulderVisibility >= 0.5 ? view : null,
    )
    const angle = sample && view && neutral && this.viewpoint.relativeTo(neutral, view)
    this.target.confidence = angle?.confidence ?? 0
    this.confident = this.target.confidence >= (this.confident ? 0.5 : 0.6)
    if (angle && this.confident) {
      this.target.azimuth = clamp(angle.azimuth, -Math.PI / 3, Math.PI / 3)
      this.target.elevation = clamp(angle.elevation, -Math.PI / 4, Math.PI / 4)
      this.angleLoss.valid(timestamp)
    }
  }

  update(now: number, dt: number, moving: boolean, smoothing: FollowSmoothing): Readonly<FollowState> {
    const p = this.positionLoss.alpha(now, dt, smoothing.positionSmoothing)
    const position = this.positionLoss.strength === 1 ? this.target : BASE_VIEW
    for (const key of ['k', 'x', 'y'] as const)
      this.state[key] = lerpScalar(this.state[key], position[key], p)
    const a = this.angleLoss.alpha(now, dt, smoothing.angleSmoothing)
    const angle = this.angleLoss.strength === 1 ? this.target : BASE_VIEW
    for (const key of ['azimuth', 'elevation'] as const)
      this.state[key] = moving ? lerpScalar(this.state[key], angle[key], a) : 0
    this.state.confidence = moving && this.angleLoss.strength === 1 ? this.target.confidence : 0
    return this.state
  }
}
