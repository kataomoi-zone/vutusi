import { observe } from '../estimation/observation'
import { estimators } from '../estimation'
import { solveFaceFrame } from '../solver/face-frame'
import { solveBodyFrame } from '../solver/body-frame'
import type { TrackingFrame } from './frame-buffer'
import type { Detection } from './detection'

export function trackingFrameFromDetection(detection: Detection, timestamp: number): TrackingFrame {
  const obs = observe(detection)
  return {
    timestamp,
    source: obs.source,
    ...solveFaceFrame(obs),
    ...solveBodyFrame(obs),
    view: estimators.viewpoint.sample(obs),
  }
}
