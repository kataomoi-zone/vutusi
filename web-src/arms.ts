import type { trackingFrameFromDetection } from './animovi/src/lib/tracking/tracking-frame'

type Frame = ReturnType<typeof trackingFrameFromDetection>

// animovi holds a lost arm for 0.5 s and fades it down over another 0.5 s, so a hand
// dropped out of view stayed up for a second. A shorter hold still rides out a missed frame.
const HOLD_MS = 250
// animovi's arms-down pose: 72° below horizontal, a turn about Z from the T-pose.
const DOWN = Math.PI / 2.5
const down = (sign: number) => [0, 0, Math.sin((sign * DOWN) / 2), Math.cos(DOWN / 2)]

/** Lowers an arm missing for longer than the hold instead of letting animovi hold it. */
export class ArmRelease {
  private seen: Record<string, number> = {}

  apply(frame: Frame) {
    if (!frame.body) return
    for (const [side, sign] of [['left', 1], ['right', -1]] as const) {
      const arm = `${side}Arm` as const,
        hand = `${side}Hand` as const
      if (frame.body[arm]) {
        this.seen[side] = frame.timestamp
        continue
      }
      if (frame.timestamp - (this.seen[side] ?? -Infinity) <= HOLD_MS) continue
      // LIMITATION: animovi turns tracked arms with the following camera but not its own
      // fallback, so with the angle followed the lowered arm leans with the camera.
      frame.body[arm] = { upper: down(sign), elbowFlex: 0, visibility: 1 }
      // The hand would otherwise keep its last turn on the lowered arm until it fades.
      if (!frame[hand]) frame[hand] = { wrist: down(sign), fingers: {} } as unknown as Frame[typeof hand]
    }
  }
}
