// HolisticLandmarker supplies face landmarks but no head rotation matrix.
import { rotationFromTwoPairs, type Quat } from '../math/quaternion'
import { cross, dot, normalize, sub, type Vector3 } from '../math/vector'
import { solverAxes, type FaceObservation } from './observation'

export interface HeadPoseEstimator {
  estimate(face: FaceObservation): Quat | null
}

function basis(rightEye: Vector3, leftEye: Vector3, nose: Vector3, forehead: Vector3) {
  const x = normalize(sub(leftEye, rightEye))
  const z = normalize(cross(x, sub(forehead, nose)))
  return dot(z, z) > 0 ? { x, y: cross(z, x) } : null
}

// Landmarks 33, 263, 2, 10 from MediaPipe's modules/face_geometry/data/canonical_face_model.obj.
const canonical = basis(
  { x: -4.445859, y: 2.663991, z: 3.173422 },
  { x: 4.445859, y: 2.663991, z: 3.173422 },
  { x: 0, y: -2.089024, z: 6.058267 },
  { x: 0, y: 8.261778, z: 4.481535 },
)!

export const landmarkBasisHeadPose: HeadPoseEstimator = {
  estimate(face) {
    if (!face[33] || !face[263] || !face[2] || !face[10]) return null
    const observed = basis(face[33], face[263], face[2], face[10])
    if (!observed) return null
    const [x, y, z, w] = rotationFromTwoPairs(canonical.x, canonical.y, observed.x, observed.y)
    const axis = solverAxes({ x, y, z })
    return [axis.x, axis.y, axis.z, w]
  },
}
