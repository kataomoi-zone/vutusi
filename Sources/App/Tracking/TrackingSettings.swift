import Foundation
import simd

enum TrackingPart: String, CaseIterable { case face, body, hands }

struct TrackingSettings {
    static let defaultSmoothing: Float = 0.5
    var smoothing = defaultSmoothing
    var trackedParts = Set(TrackingPart.allCases)
    var headFront = simd_quatf.identity
    var framing = CameraFraming()
    var follow = CameraFollowSettings()

    func json() throws -> String {
        try PackedEngine.json([
            "smoothing": smoothing, "headFront": headFront.components,
            "parts": [
                "face": trackedParts.contains(.face), "torso": trackedParts.contains(.body),
                "arms": trackedParts.contains(.hands), "hands": trackedParts.contains(.hands),
            ],
            "cameraFollow": follow.cameraFollow.rawValue,
            "positionSmoothing": follow.positionSmoothing, "angleSmoothing": follow.angleSmoothing,
            "aspect": Double(CameraIdentifiers.width) / Double(CameraIdentifiers.height),
            "framing": JSONSerialization.jsonObject(with: JSONEncoder().encode(framing)),
        ])
    }
}
