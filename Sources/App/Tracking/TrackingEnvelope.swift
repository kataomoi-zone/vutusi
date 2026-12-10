import Foundation

struct TrackingEnvelope: Decodable {
    struct Detected: Decodable {
        let face, body, leftHand, rightHand, leftArm, rightArm: Bool
    }
    let epoch, seq: Int
    let captureMs, postMs: Double
    let frame: String
    let hasBlendshapes: Bool
    let detected: Detected
    var latency: Double { postMs - captureMs }
    static var now: Double { Double(DispatchTime.now().uptimeNanoseconds) / 1e6 }
}

struct CaptureClock {
    private var latest: (epoch: Int, time: Double)?

    mutating func hostTime(_ frame: TrackingEnvelope, received: Double) -> Double {
        let mapped = received - frame.latency
        if let latest, frame.epoch < latest.epoch { return mapped }
        // Queued messages can arrive closer together than their page latencies differ.
        let time = latest.flatMap { $0.epoch == frame.epoch ? max(mapped, $0.time) : nil } ?? mapped
        latest = (frame.epoch, time)
        return time
    }
}

struct DrawClock {
    private var last: Double?

    mutating func advance(to now: Double, initial: Double) -> Double {
        defer { last = now }
        return min(0.1, max(0.000001, last.map { (now - $0) / 1000 } ?? initial))
    }
}

struct CameraHUDClock {
    private var nextUpdate = -Double.infinity

    mutating func shouldSend(at now: Double, visible: Bool) -> Bool {
        guard visible, now >= nextUpdate else { return false }
        nextUpdate = now + 100
        return true
    }
}
