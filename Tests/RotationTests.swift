import simd
import Testing

@Test func eulerRoundTripAppliesXFirst() {
    let angles = Euler(x: 0.4, y: -0.7, z: 1.1)
    let q = quat(angles)
    let v = SIMD3<Float>(1, 0, 0)
    let expected = SIMD3<Float>(cos(angles.z) * cos(angles.y), sin(angles.z) * cos(angles.y), -sin(angles.y))
    #expect(simd_distance(q.act(v), expected) < 1e-5)
    let result = euler(q)
    #expect(abs(result.x - angles.x) < 1e-5)
    #expect(abs(result.y - angles.y) < 1e-5)
    #expect(abs(result.z - angles.z) < 1e-5)
}

@Test(arguments: [Float.pi / 2, -Float.pi / 2]) func gimbalLockPreservesRotation(pitch: Float) {
    let q = quat(Euler(x: 0.3, y: pitch, z: 0.8)).normalized
    let result = euler(q)
    #expect(result.x == 0)
    #expect(abs(result.y - pitch) < 1e-5)
    #expect(abs(simd_dot(q.vector, quat(result).vector)) > 1 - 1e-6)
}
