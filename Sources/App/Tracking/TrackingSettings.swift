import Foundation
import simd

enum TrackingPart: String, CaseIterable { case face, body, hands }

struct TrackingSettings {
    static let defaultSmoothing: Float = 0.5
    var smoothing = defaultSmoothing
    var trackedParts = Set(TrackingPart.allCases)
    var headFront = simd_quatf.identity

    func json() throws -> String {
        // Framing only supplies an identity orbit; RealityKit owns the camera.
        try PackedEngine.json([
            "smoothing": smoothing, "headFront": headFront.components,
            "parts": [
                "face": trackedParts.contains(.face), "torso": trackedParts.contains(.body),
                "arms": trackedParts.contains(.hands), "hands": trackedParts.contains(.hands),
            ],
            "cameraFollow": "off", "angleSmoothing": 0, "positionSmoothing": 0, "aspect": 1,
            "framing": ["azimuth": 0, "polar": Double.pi / 2, "distance": 1, "offset": [0, 0, 0]] as [String: Any],
        ])
    }
}
