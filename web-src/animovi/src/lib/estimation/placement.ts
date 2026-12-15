// MediaPipe's world landmarks are hip-centered and contain no subject-to-camera translation.
import { length, sub } from '../math/vector'
import type { Observation } from './observation'

export interface PlacementSample {
  anchor: { x: number; y: number }
  scale: number
}
export interface PlacementEstimator {
  sample(obs: Observation): PlacementSample | null
  relativeTo(
    neutral: PlacementSample,
    sample: PlacementSample,
  ): { offset: { x: number; y: number }; distanceRatio: number }
}
export const faceAnchorPlacement: PlacementEstimator = {
  sample({ face }) {
    if (!face[168] || !face[33] || !face[263]) return null
    const { x, y } = face[168]
    const scale = length(sub(face[33], face[263]))
    return Number.isFinite(x) && Number.isFinite(y) && Number.isFinite(scale) && scale > 0
      ? { anchor: { x, y }, scale }
      : null
  },
  relativeTo(neutral, sample) {
    return {
      offset: { x: sample.anchor.x - neutral.anchor.x, y: sample.anchor.y - neutral.anchor.y },
      distanceRatio: sample.scale / neutral.scale,
    }
  },
}
