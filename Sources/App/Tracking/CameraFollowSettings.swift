import Foundation

enum CameraFollowMode: String, Codable, CaseIterable {
    case off, position, moving = "position-and-angle"

    var label: String {
        switch self {
        case .off: "Off"
        case .position: "Follow position"
        case .moving: "Moving camera"
        }
    }
}

struct CameraFollowSettings: Codable, Equatable {
    struct Control {
        let range: ClosedRange<Double>
        let initial: Double
        let step = 0.05
    }

    static let position = Control(range: 0...1, initial: 0.30)
    static let angle = Control(range: 0...2, initial: 0.80)
    var cameraFollow = CameraFollowMode.position
    var positionSmoothing = position.initial
    var angleSmoothing = angle.initial

    static func load(_ defaults: UserDefaults) -> Self {
        guard let data = defaults.data(forKey: "cameraFollowSettings"),
              let value = try? JSONDecoder().decode(Self.self, from: data),
              position.range.contains(value.positionSmoothing), angle.range.contains(value.angleSmoothing)
        else { return Self() }
        return value
    }

    func save(_ defaults: UserDefaults) {
        if let data = try? JSONEncoder().encode(self) { defaults.set(data, forKey: "cameraFollowSettings") }
    }
}
