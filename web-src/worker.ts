// TrackingApplier still consumes landmark ratios alongside animovi's solver output.
// Blendshapes require the MediaPipe 1.2.0 fix for https://github.com/google-ai-edge/mediapipe/issues/5576.

import { FilesetResolver, HolisticLandmarker } from './vendor/vision_bundle.mjs'
import { solveHolistic } from './animovi/solver/holistic-solver'
import { nextDelegate, type DelegateState } from './delegate'

// WebKit compiles Metal shaders per app: a cold GPU produced no blendshape frame in 40 s.
// On the same M4 Max, CPU detected its first frame in 0.14 s and sustained 29 fps.
let state: DelegateState = { delegate: 'CPU', failures: 0 }
let landmarker: HolisticLandmarker | null = null

async function init() {
  try {
    await open('initial delegate')
  } catch (err) {
    const reason = `${state.delegate} init: ${err}`
    state = nextDelegate(state, 'initError')
    await open(reason)
  }
}

async function open(reason: string) {
  // Module imports keep the loader's factory off self, and MediaPipe clears it after
  // each create. Evaluate the bundled loader globally for each delegate.
  const loaderURL = new URL('vendor/wasm/vision_wasm_internal.js', import.meta.url)
  ;(0, eval)(await (await fetch(loaderURL)).text())
  const vision = await FilesetResolver.forVisionTasks(new URL('vendor/wasm', import.meta.url).href)
  landmarker = await HolisticLandmarker.createFromOptions(vision, {
    baseOptions: {
      modelAssetPath: new URL('vendor/holistic_landmarker.task', import.meta.url).href,
      delegate: state.delegate,
    },
    runningMode: 'VIDEO',
    outputFaceBlendshapes: true,
  })
  self.postMessage({ type: 'ready', delegate: state.delegate, reason })
}

function initFailed(err: unknown) {
  self.postMessage({ type: 'error', fatal: true, message: `${state.delegate} init: ${err}` })
}

init().catch(initFailed)

type Landmark = { x: number; y: number; z: number }

// Face mesh indices; "left" is the subject's left, as in animovi's face-solver.ts.
const LEFT_EYE = { upper: 386, lower: 374, outer: 263, inner: 362 }
const RIGHT_EYE = { upper: 159, lower: 145, outer: 33, inner: 133 }
const UPPER_LIP = 13, LOWER_LIP = 14, MOUTH_LEFT = 291, MOUTH_RIGHT = 61

/**
 * Ratios that do not change with the distance to the camera: each eye's opening over
 * its own width, and the mouth's opening and width over the distance between the outer
 * eye corners. Distances are 3D in pixels (z is in x's units), so turning the head
 * shrinks the width and the gap alike.
 */
function faceMetrics(face: Landmark[], width: number, height: number): Record<string, number> {
  const dist = (a: number, b: number) =>
    Math.hypot((face[a].x - face[b].x) * width, (face[a].y - face[b].y) * height, (face[a].z - face[b].z) * width)
  const eye = (e: typeof LEFT_EYE) => dist(e.upper, e.lower) / dist(e.outer, e.inner)
  const interocular = dist(LEFT_EYE.outer, RIGHT_EYE.outer)
  return {
    eyeLeft: eye(LEFT_EYE),
    eyeRight: eye(RIGHT_EYE),
    mouthOpen: dist(UPPER_LIP, LOWER_LIP) / interocular,
    mouthWidth: dist(MOUTH_LEFT, MOUTH_RIGHT) / interocular,
  }
}

self.onmessage = async (e: MessageEvent<{ bitmap: ImageBitmap; timestamp: number }>) => {
  const { bitmap, timestamp } = e.data
  try {
    if (!landmarker) return
    let r
    try {
      r = landmarker.detectForVideo(bitmap, timestamp)
    } catch (err) {
      const previous = state.delegate
      state = nextDelegate(state, 'detectError')
      if (state.delegate === previous) throw err
      try {
        landmarker.close()
      } catch (closeError) {
        console.warn(`${previous} landmarker close:`, closeError)
      }
      landmarker = null
      await open(`${previous} detect: ${err}`).catch(initFailed)
      return
    }
    state = nextDelegate(state, 'success')
    const result = solveHolistic({
      face: r.faceLandmarks[0] ?? [],
      pose: r.poseLandmarks[0] ?? [],
      poseWorld: r.poseWorldLandmarks?.[0] ?? [],
      leftHand: r.leftHandLandmarks[0] ?? [],
      rightHand: r.rightHandLandmarks[0] ?? [],
    })
    // Kept apart so that a failure here never costs the tracking result.
    let metrics: Record<string, number> = {}
    try {
      if (r.faceLandmarks[0]?.length) metrics = faceMetrics(r.faceLandmarks[0], bitmap.width, bitmap.height)
    } catch (err) {
      self.postMessage({ type: 'error', message: `face metrics: ${err}` })
    }
    // The raw landmarks are drawn over the camera view (main.js) and go no further.
    const landmarks = {
      face: r.faceLandmarks[0] ?? [],
      pose: r.poseLandmarks[0] ?? [],
      leftHand: r.leftHandLandmarks[0] ?? [],
      rightHand: r.rightHandLandmarks[0] ?? [],
    }
    const blendshapes = Object.fromEntries((r.faceBlendshapes[0]?.categories ?? []).map(c => [c.categoryName, c.score]))
    self.postMessage({ type: 'result', result, blendshapes, faceMetrics: metrics, landmarks, timestamp })
  } catch (err) {
    self.postMessage({ type: 'error', message: `detect: ${err}`, timestamp })
  } finally {
    bitmap.close()
  }
}
