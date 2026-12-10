import { AvatarDriverCore, type DriverSettings } from '../avatar/avatar-driver-core'
import type { Bindings } from '../avatar/expression-router-core'
import type { AvatarMetrics } from '../avatar/rest-metrics'
import { baseCamera, composeCamera, type CameraBase } from '../camera/compose-camera'
import type { CameraFollow, FollowSmoothing } from '../camera/follow-controls'
import type { CameraFraming } from '../camera/framing'
import { BASE_VIEW, ViewpointFollower, type FollowState } from '../camera/viewpoint-follower'
import type { TrackingFrame } from '../tracking/frame-buffer'
import { parsePhoneFace, type FaceSample } from '../tracking/ifacialmocap'

export type DrawSettings = DriverSettings &
  FollowSmoothing & { cameraFollow: CameraFollow } & (
    { base: CameraBase } | { framing: CameraFraming; aspect: number }
  )

export type OnCamera = (camera: ReturnType<typeof composeCamera>['camera'], follow: Readonly<FollowState>) => void

export class Engine {
  readonly driver: AvatarDriverCore
  private phone?: FaceSample
  private epoch = -Infinity
  private seq = -Infinity
  private poseTracking = true
  constructor(
    bones: readonly string[],
    bindings: Bindings,
    private metrics: AvatarMetrics | null,
    readonly follower = new ViewpointFollower(),
  ) {
    this.driver = new AvatarDriverCore(bones, bindings)
  }

  observe(epoch: number, seq: number, frame: TrackingFrame, poseTracking = this.poseTracking) {
    if (epoch < this.epoch || (epoch === this.epoch && seq <= this.seq)) return false
    this.driver.observe(frame, seq, epoch !== this.epoch)
    this.follower.observe(epoch, frame.timestamp, frame.placement, poseTracking && frame.body ? frame.view : null)
    this.epoch = epoch
    this.seq = seq
    return true
  }

  observePhone(text: string, timestamp: number) {
    if (!Number.isFinite(timestamp) || (this.phone && timestamp < this.phone.timestamp)) return false
    const face = parsePhoneFace(text)
    if (!face) return false
    this.phone = { timestamp, face }
    return true
  }

  draw(now: number, dt: number, settings: DrawSettings, onCamera?: OnCamera) {
    this.poseTracking = settings.parts.torso
    const state = this.follower.update(now, dt, settings.cameraFollow === 'position-and-angle', settings)
    const follow = settings.cameraFollow === 'off' ? BASE_VIEW : state
    const base = 'base' in settings ? settings.base : baseCamera(settings.framing, this.metrics!, settings.aspect)
    const { camera, C } = composeCamera(base, follow)
    onCamera?.(camera, follow)
    const driver = this.driver.update(now, dt, settings, C, this.phone)
    return { camera, C, follow, driver, detectedHead: this.driver.detectedHead }
  }
}
