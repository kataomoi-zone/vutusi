import { FilesetResolver, HolisticLandmarker } from './vendor/vision_bundle.mjs'
import { detectionFromResult } from './animovi/src/lib/tracking/detection'
import { trackingFrameFromDetection } from './animovi/src/lib/tracking/tracking-frame'
import { nextDelegate, type DelegateState } from './delegate'
import { ArmRelease } from './arms'
import { Eyelids } from './eyelids'
import { isUpright } from './face-guard'
import { reshapeTorso } from './torso'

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

let seq = 0
const eyelids = new Eyelids()
const arms = new ArmRelease()

self.onmessage = async (e: MessageEvent<{ bitmap: ImageBitmap; captureMs: number; epoch: number; overlay: boolean }>) => {
  const { bitmap, captureMs, epoch, overlay } = e.data
  try {
    if (!landmarker) return
    let r
    try {
      r = landmarker.detectForVideo(bitmap, captureMs)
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
    const detection = detectionFromResult(r, { width: bitmap.width, height: bitmap.height })
    const frame = trackingFrameFromDetection(detection, captureMs)
    // A face half out of view can come back upside down; the avatar holds its last head instead.
    if (frame.face && !isUpright(frame.face.rotation)) frame.face = null
    if (frame.face) eyelids.apply(frame.face.blendshapes)
    if (frame.body?.torso) frame.body.torso = reshapeTorso(frame.body.torso)
    const detected = { face: !!frame.face, body: !!frame.body, leftHand: !!frame.leftHand, rightHand: !!frame.rightHand,
      leftArm: !!frame.body?.leftArm, rightArm: !!frame.body?.rightArm }
    arms.apply(frame)
    const { face, pose, leftHand, rightHand, blendshapes } = detection
    self.postMessage({ type: 'result', epoch, seq: ++seq, captureMs, frame, detected,
      hasBlendshapes: blendshapes.length > 0,
      landmarks: overlay ? { face, pose, leftHand, rightHand } : undefined })
  } catch (err) {
    self.postMessage({ type: 'error', message: `detect: ${err}`, captureMs })
  } finally {
    bitmap.close()
  }
}
