// Runs in a WKWebView that is invisible unless the camera view is shown
// (WebTracker.swift). Captures the camera, feeds one
// frame at a time to the worker, and hands each result to Swift as a JSON string.
// Swift calls vutusi.start() / vutusi.stop() as the camera becomes needed or not.

const TARGET_INTERVAL_MS = 1000 / 25 // tracking at 25fps, under the 30fps rendering

const post = (msg) => window.webkit.messageHandlers.tracking.postMessage(JSON.stringify(msg))
window.addEventListener('error', (e) => post({ type: 'error', message: `${e.message} @ ${e.filename}:${e.lineno}` }))
window.addEventListener('unhandledrejection', (e) => post({ type: 'error', message: String(e.reason) }))

const video = document.getElementById('video')
const worker = new Worker('worker.js', { type: 'module' })
let workerReady = false
let running = false
let busy = false
let timer = null
let last = 0

worker.onmessage = (e) => {
  const msg = e.data
  busy = false
  if (msg.type === 'ready') {
    workerReady = true
    post(msg)
  } else if (msg.type === 'result') {
    if (msg.epoch !== generation || !running) return
    const { landmarks, epoch, seq, captureMs, hasBlendshapes } = msg
    const f = msg.frame
    const detected = { face: !!f.face, body: !!f.body, leftHand: !!f.leftHand, rightHand: !!f.rightHand,
      leftArm: !!f.body?.leftArm, rightArm: !!f.body?.rightArm }
    post({ type: 'result', envelope: { epoch, seq, captureMs, hasBlendshapes, detected, frame: JSON.stringify(f), postMs: performance.now() } })
    if (overlay && landmarks) draw(landmarks, msg.frame)
  } else {
    if (msg.fatal) workerReady = false
    post(msg)
  }
}

// The camera view (WebTracker.setVisible): MediaPipe's landmarks over the image, and
// what the solvers made of the arms, to tell a misread from a bad solve.
const canvas = document.getElementById('overlay')
const ctx = canvas.getContext('2d')
const arms = document.getElementById('arms')
const blendshapes = document.getElementById('blendshapes')
let overlay = false
// The subject's left (pose 11/13/15, leftHand) and right.
const LEFT_COLOR = '#ff9f1c'
const RIGHT_COLOR = '#2ec4f1'
const POSE_CHAINS = [[[11, 13, 15], LEFT_COLOR], [[12, 14, 16], RIGHT_COLOR], [[23, 11, 12, 24, 23], '#ffffff']]
const HAND_CHAINS = [[0, 1, 2, 3, 4], [0, 5, 6, 7, 8], [0, 9, 10, 11, 12], [0, 13, 14, 15, 16], [0, 17, 18, 19, 20]]
// Below this the pose solver ignores the point (body-frame.ts).
const VISIBLE = 0.5

function clearOverlay() {
  ctx.clearRect(0, 0, canvas.width, canvas.height)
  arms.textContent = ''
  blendshapes.textContent = ''
}

function draw(landmarks, result) {
  const w = video.videoWidth
  const h = video.videoHeight
  if (canvas.width !== w) canvas.width = w
  if (canvas.height !== h) canvas.height = h
  ctx.clearRect(0, 0, w, h)
  const line = (points, color) => {
    ctx.strokeStyle = color
    ctx.beginPath()
    points.forEach((p, i) => (i ? ctx.lineTo(p.x * w, p.y * h) : ctx.moveTo(p.x * w, p.y * h)))
    ctx.stroke()
  }
  const dot = (p, color, r) => {
    ctx.fillStyle = color
    ctx.beginPath()
    ctx.arc(p.x * w, p.y * h, r, 0, 2 * Math.PI)
    ctx.fill()
  }

  for (const p of landmarks.face) dot(p, 'rgb(255 255 255 / 0.4)', 1)
  ctx.lineWidth = 2
  for (const [hand, color] of [[landmarks.leftHand, LEFT_COLOR], [landmarks.rightHand, RIGHT_COLOR]]) {
    if (hand.length) HAND_CHAINS.forEach((chain) => line(chain.map((i) => hand[i]), color))
  }
  const pose = landmarks.pose
  if (pose.length) {
    ctx.lineWidth = 4
    for (const [chain, color] of POSE_CHAINS) {
      line(chain.map((i) => pose[i]), color)
      // Faded where the solver would not trust the point.
      for (const i of chain) dot(pose[i], (pose[i].visibility ?? 0) < VISIBLE ? '#666666' : color, 6)
    }
  }

  // The pose model's own wrist. The solver uses the hand's instead, and leaves the arm
  // off without a hand (body-frame.ts).
  const wrist = (i) => {
    const p = pose[i]
    return p ? `pose wrist vis ${(p.visibility ?? 0).toFixed(2)} at (${p.x.toFixed(2)}, ${p.y.toFixed(2)})` : 'no pose'
  }
  const on = (v) => (v ? 'on ' : 'off')
  arms.textContent = [
    `left  arm ${on(result.body?.leftArm)} hand ${on(result.leftHand)} ${wrist(15)}`,
    `right arm ${on(result.body?.rightArm)} hand ${on(result.rightHand)} ${wrist(16)}`,
  ].join('\n')
}

function tick() {
  if (!running) return
  const now = performance.now()
  if (workerReady && !busy && video.readyState >= 2 && now - last >= TARGET_INTERVAL_MS) {
    last = now
    busy = true
    const epoch = generation
    createImageBitmap(video).then(
      (bitmap) => worker.postMessage({ bitmap, captureMs: now, epoch, overlay }, [bitmap]),
      () => { busy = false },
    )
  }
  // setTimeout rather than requestAnimationFrame: rAF ran at 22fps in this web view, this at 25.
  timer = setTimeout(tick, 5)
}

// The camera chosen in the settings, matched by name (Swift lists cameras with
// AVFoundation, whose names WebKit uses as labels), else the first camera that is not
// Vutusi Camera: the default can be Vutusi Camera itself, which then tracks the
// avatar's own image. Labels are only exposed after a first getUserMedia in the page.
let preferredCamera = ''
async function physicalCameraId() {
  const find = async () => {
    const cameras = (await navigator.mediaDevices.enumerateDevices()).filter(
      (d) => d.kind === 'videoinput' && d.label && !d.label.startsWith('Vutusi Camera'),
    )
    return cameras.find((d) => d.label === preferredCamera) ?? cameras[0]
  }
  let device = await find()
  if (!device) {
    const probe = await navigator.mediaDevices.getUserMedia({ video: true })
    probe.getTracks().forEach((t) => t.stop())
    device = await find()
  }
  if (!device) throw new Error('no camera other than Vutusi Camera')
  return device.deviceId
}

// Each start() takes a new generation; a stop() or a later start() makes an earlier
// one stale, and a stale start() releases the camera it was still opening.
let generation = 0

window.vutusi = {
  async start(lastNativeEpoch = 0) {
    if (running) return
    running = true
    // A replacement WebContent process must start after the epoch Swift last observed.
    generation = Math.max(lastNativeEpoch, generation) + 1
    const mine = generation
    try {
      const deviceId = await physicalCameraId()
      const stream = await navigator.mediaDevices.getUserMedia({
        video: { deviceId: { exact: deviceId }, width: 640, height: 480 },
      })
      if (mine !== generation) {
        stream.getTracks().forEach((t) => t.stop())
        return
      }
      video.srcObject = stream
      // An unplugged camera ends its track; start again, which falls back to another one.
      // stop() below does not fire this event.
      stream.getVideoTracks()[0]?.addEventListener('ended', () => {
        if (mine !== generation) return
        window.vutusi.stop()
        post({ type: 'error', message: 'camera: disconnected' })
        window.vutusi.start()
      })
      const track = stream.getVideoTracks()[0]
      // What the camera delivers, which the constraints above only request.
      const { width, height, frameRate } = track?.getSettings() ?? {}
      post({ type: 'camera', label: track?.label, width, height, frameRate })
      await video.play()
      if (mine !== generation) return
      post({ type: 'camera', on: true })
      tick()
    } catch (e) {
      if (mine !== generation) return
      // Releases a camera that opened before the failure.
      window.vutusi.stop()
      post({ type: 'error', message: `camera: ${e}` })
    }
  },
  stop() {
    generation++
    running = false
    clearTimeout(timer)
    video.srcObject?.getTracks().forEach((t) => t.stop())
    video.srcObject = null
    // The last frame's landmarks would stay over a black or another camera's image.
    clearOverlay()
    post({ type: 'camera', on: false })
  },
  setBlendshapes(values) {
    if (!overlay || !running) return
    blendshapes.replaceChildren(...Object.keys(values).sort().map((name) => {
      const cell = document.createElement('span')
      cell.textContent = `${name} ${values[name].toFixed(2)}`
      return cell
    }))
  },
  setOverlay(on) {
    overlay = on
    if (!on) clearOverlay()
  },
  async setCamera(name) {
    preferredCamera = name
    if (running) {
      this.stop()
      await this.start()
    }
  },
}
post({ type: 'loaded' })
