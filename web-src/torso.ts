import { headingLeanToQuat, type Quat } from './animovi/src/lib/math/quaternion'

// MediaPipe's shoulder depth reads a turn short and animovi's driver halves it again, so a
// turned body barely turned the avatar. A camera above the screen also tilts the shoulder
// line as the body turns, which the avatar showed as a lean.
const HEADING_GAIN = 2
const LEAN_GAIN = 0.5

/** A tracked torso (heading, then lean, as headingLeanToQuat builds it) with more turn and less lean. */
export function reshapeTorso([, y, z, w]: readonly number[]): Quat {
  const heading = 2 * Math.atan2(y, w),
    lean = 2 * Math.atan2(z, w)
  // The driver halves the heading and stops at 45°, which a quarter turn here already reaches.
  const turned = Math.max(-Math.PI / 2, Math.min(Math.PI / 2, heading * HEADING_GAIN))
  return headingLeanToQuat(turned, lean * LEAN_GAIN)
}
