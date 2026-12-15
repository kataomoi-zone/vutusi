// MediaPipe reports no camera azimuth or elevation relative to the subject.
import { length, sub } from '../math/vector'
import { faceAnchorPlacement } from './placement'
import type { Observation } from './observation'

export interface ViewSample {
  shoulderWidth: number
  shoulderToFaceX: number
  shoulderToFaceY: number
  shoulderDepthRatio: number
  shoulderVisibility: number
}
export interface ViewpointEstimator {
  sample(obs: Observation): ViewSample | null
  relativeTo(
    neutral: ViewSample,
    sample: ViewSample,
  ): { azimuth: number; elevation: number; confidence: number }
}
export const shoulderCues: ViewpointEstimator = {
  sample(obs) {
    const placement = faceAnchorPlacement.sample(obs)
    const left = obs.pose[11],
      right = obs.pose[12]
    if (!placement || !left || !right) return null
    const lWorld = obs.poseWorld[11],
      rWorld = obs.poseWorld[12]
    const world = lWorld && rWorld && sub(rWorld, lWorld)
    const span = world && length(world)
    const width = Math.hypot(left.x - right.x, left.y - right.y) / placement.scale
    if (!span || !Number.isFinite(span) || !(width > 0) || !Number.isFinite(width)) return null
    return {
      shoulderWidth: width,
      shoulderToFaceX: ((left.x + right.x) / 2 - placement.anchor.x) / placement.scale,
      shoulderToFaceY: ((left.y + right.y) / 2 - placement.anchor.y) / placement.scale,
      shoulderDepthRatio: world.z / span,
      shoulderVisibility: Math.min(left.visibility ?? 0, right.visibility ?? 0),
    }
  },
  relativeTo(neutral, sample) {
    // Shoulder foreshortening has no sign. Require depth and lateral parallax to agree on the side.
    const side = Math.sign(sample.shoulderDepthRatio - neutral.shoulderDepthRatio)
    const lateral = (sample.shoulderToFaceX - neutral.shoulderToFaceX) / 2
    // Face-scale drift alone changes the normalized width by about 4% on the fixed clip.
    const foreshortening = Math.acos(
      Math.min(1, sample.shoulderWidth / (0.95 * neutral.shoulderWidth)),
    )
    return {
      azimuth: side * Math.min(foreshortening, Math.max(0, side * lateral)),
      elevation: (sample.shoulderToFaceY - neutral.shoulderToFaceY) / 3,
      confidence: sample.shoulderVisibility,
    }
  },
}
