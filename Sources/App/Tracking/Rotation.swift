import simd

/// ZYX Euler angles (three.js order 'ZYX': x applies first) to a quaternion.
func quat(_ e: Euler) -> simd_quatf {
    simd_quatf(angle: e.z, axis: [0, 0, 1]) * simd_quatf(angle: e.y, axis: [0, 1, 0]) * simd_quatf(angle: e.x, axis: [1, 0, 0])
}

/// A unit quaternion to ZYX Euler angles.
func euler(_ q: simd_quatf) -> Euler {
    let (x, y, z, w) = (q.imag.x, q.imag.y, q.imag.z, q.real)
    let sinY = 2 * (w * y - x * z)
    if abs(sinY) >= 0.9999999 {
        return Euler(x: 0, y: (.pi / 2) * (sinY < 0 ? -1 : 1), z: atan2(-(2 * (x * y - w * z)), 1 - 2 * (x * x + z * z)))
    }
    return Euler(
        x: atan2(2 * (w * x + y * z), 1 - 2 * (x * x + y * y)),
        y: asin(sinY),
        z: atan2(2 * (w * z + x * y), 1 - 2 * (y * y + z * z)))
}

/// The rotation taking the orthonormal pair `from` onto `to` (same handedness).
func rotation(from: (SIMD3<Float>, SIMD3<Float>), to: (SIMD3<Float>, SIMD3<Float>)) -> simd_quatf {
    let local = simd_float3x3(from.0, from.1, cross(from.0, from.1))
    let world = simd_float3x3(to.0, to.1, cross(to.0, to.1))
    return simd_quatf(world * local.transpose)
}
