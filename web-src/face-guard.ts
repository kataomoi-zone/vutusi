/**
 * Whether a head rotation (solver space, [x, y, z, w]) keeps the head's up axis above
 * horizontal. A neck cannot tilt the head further, so such a face is a misread.
 */
export function isUpright([x, , z]: readonly number[]) {
  // The y component of the rotated +Y axis.
  return 1 - 2 * (x * x + z * z) > 0
}
