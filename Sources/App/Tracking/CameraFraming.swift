import Foundation

struct CameraFraming: Codable, Equatable {
    static let fieldOfViewDegrees: Float = 30
    static let distances = 0.8...8.0
    static let poles = (0.1 * Double.pi)...(0.9 * Double.pi)
    var azimuth = 0.0
    var polar = Double.pi / 2
    var distance = 3.4
    var offset = SIMD3<Double>(0, 0.2, 0)

    mutating func orbit(dx: Double, dy: Double, height: Double, mirrored: Bool) {
        let radians = 2 * Double.pi / height
        azimuth += dx * radians * (mirrored ? 1 : -1)
        polar = min(Self.poles.upperBound, max(Self.poles.lowerBound, polar - dy * radians))
    }

    mutating func dolly(by factor: Double) {
        distance = min(Self.distances.upperBound, max(Self.distances.lowerBound, distance * factor))
    }

    private var valid: Bool {
        azimuth.isFinite && polar > 0 && polar < .pi && distance.isFinite && distance > 0
            && offset.x.isFinite && offset.y.isFinite && offset.z.isFinite
    }

    static func load(_ defaults: UserDefaults) -> Self {
        guard let data = defaults.data(forKey: "cameraFraming"), let value = try? JSONDecoder().decode(Self.self, from: data),
            value.valid else { return Self() }
        return value
    }

    func save(_ defaults: UserDefaults) {
        guard valid, let data = try? JSONEncoder().encode(self) else { return }
        defaults.set(data, forKey: "cameraFraming")
    }

    static func migrate(_ defaults: UserDefaults, convert: (Double, Double) -> Self) -> Self? {
        guard defaults.object(forKey: "framingZoom") != nil || defaults.object(forKey: "framingOffset") != nil else { return nil }
        let zoom = defaults.object(forKey: "framingZoom") as? Double ?? 1
        let offset = defaults.double(forKey: "framingOffset")
        let value: Self
        if defaults.object(forKey: "cameraFraming") != nil {
            value = load(defaults)
        } else if zoom.isFinite && offset.isFinite && (zoom != 1 || offset != 0) {
            value = convert(zoom, offset)
        } else {
            value = Self()
        }
        let result = value.valid ? value : Self()
        result.save(defaults)
        defaults.removeObject(forKey: "framingZoom")
        defaults.removeObject(forKey: "framingOffset")
        return result
    }
}
