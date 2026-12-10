import Foundation
import os
import simd

struct Euler { let x, y, z: Float }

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

func loadHeadFront(_ defaults: UserDefaults) -> simd_quatf {
    if let v = (defaults.array(forKey: "headFront") as? [NSNumber])?.map(\.floatValue), v.count == 4, v.allSatisfy(\.isFinite) {
        let q = simd_quatf(ix: v[0], iy: v[1], iz: v[2], r: v[3])
        if q.length.isFinite && q.length > 0 { return q.normalized }
    }
    if defaults.object(forKey: "headOffset") != nil {
        // Image position and face size cannot be converted into a head rotation.
        defaults.removeObject(forKey: "headOffset")
        Logger(subsystem: logSubsystem, category: "HeadCalibration").notice("Head calibration reset; use Set Current Head to calibrate again.")
    }
    return .identity
}

extension simd_quatf {
    static let identity = simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)
    var frontDescription: String {
        let head = euler(self)
        if head.x == 0 && head.y == 0 && head.z == 0 { return "Straight" }
        func degrees(_ x: Float) -> Int { Int((x * 180 / .pi).rounded()) }
        let tilt = degrees(head.z)
        return "pitch \(degrees(head.x))° yaw \(degrees(head.y))°" + (tilt == 0 ? "" : " roll \(tilt)°")
    }
    var components: [Float] { [imag.x, imag.y, imag.z, real] }
}
