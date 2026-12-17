import Foundation
import Testing
import simd

private let root = URL(fileURLWithPath: #filePath).resolvingSymlinksInPath().deletingLastPathComponent()
    .deletingLastPathComponent()
let engineScript = root.appendingPathComponent("web/engine.js")

@MainActor @Test func packedDrawsMatchNodeAcrossLossAndRestart() throws {
    struct Replay: Decodable {
        struct Event: Decodable {
            var time: Double
            var epoch, seq: Int?
            var frame: String?
            var dt: Double?
            var expected: [Float?]?
        }
        var config: String
        var events: [Event]
    }
    let data = try Data(contentsOf: root.appendingPathComponent("build/engine-replay.json"))
    let replay = try JSONDecoder().decode(Replay.self, from: data)
    let config = try #require(try JSONSerialization.jsonObject(with: Data(replay.config.utf8)) as? [String: Any])
    let engine = try PackedEngine(script: engineScript, config: config)
    for event in replay.events {
        if let epoch = event.epoch, let seq = event.seq, let frame = event.frame {
            try engine.observe(epoch: epoch, seq: seq, frame: frame, timestamp: event.time)
        } else {
            try engine.draw(now: event.time, dt: try #require(event.dt))
            let expected = try #require(event.expected)
            #expect(engine.slots.count == expected.count)
            for (actual, wanted) in zip(engine.slots, expected) {
                if let wanted { #expect(abs(actual - wanted) < 1e-5) } else { #expect(actual.isNaN) }
            }
        }
    }
}

@Test func legacyImageOffsetResetsToIdentity() throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    defaults.set([0.0, 0.2], forKey: "headOffset")
    #expect(loadHeadFront(defaults).vector == simd_quatf.identity.vector)
    #expect(defaults.object(forKey: "headOffset") == nil)
    #expect(loadHeadFront(defaults).vector == simd_quatf.identity.vector)
}

@Test func pageLatencyAndActualDrawIntervalsUseMilliseconds() throws {
    let envelope = TrackingEnvelope(
        epoch: 2, seq: 1, captureMs: 320, postMs: 345, frame: "{}", hasBlendshapes: false,
        detected: .init(face: false, body: false, leftHand: false, rightHand: false, leftArm: false, rightArm: false))
    var capture = CaptureClock()
    #expect(capture.hostTime(envelope, received: 10000) == 9975)
    var clock = DrawClock()
    #expect(clock.advance(to: 10000, initial: 1 / 30) == 1.0 / 30)
    #expect(clock.advance(to: 10045, initial: 1 / 30) == 0.045)
    #expect(clock.advance(to: 15045, initial: 1 / 30) == 0.1)
    #expect(clock.advance(to: 15045, initial: 1 / 30) > 0)
}

@Test(arguments: TrackingPart.allCases) func independentPartControls(part: TrackingPart) throws {
    var settings = TrackingSettings()
    settings.trackedParts = [part]
    let json = try JSONSerialization.jsonObject(with: Data(settings.json().utf8)) as? [String: Any]
    let parts = try #require(json?["parts"] as? [String: Bool])
    #expect(parts == ["face": part == .face, "torso": part == .body, "arms": part == .hands, "hands": part == .hands])
}

@Test func stalledDeliveryKeepsNewerCaptureInSameEpoch() {
    func frame(_ epoch: Int, _ seq: Int, post: Double) -> TrackingEnvelope {
        TrackingEnvelope(epoch: epoch, seq: seq, captureMs: 100 + Double(seq), postMs: post,
            frame: "{}", hasBlendshapes: false, detected: .init(face: false, body: false, leftHand: false,
                rightHand: false, leftArm: false, rightArm: false))
    }
    var clock = CaptureClock()
    let first = clock.hostTime(frame(1, 1, post: 115), received: 1000)
    let next = clock.hostTime(frame(1, 2, post: 150), received: 1000.01)
    #expect(next >= first)
    let restarted = clock.hostTime(frame(2, 1, post: 170), received: 1001)
    #expect(restarted == 932)
}

@Test func cameraHUDUpdatesOnlyWhileVisibleAtTenHertz() {
    var clock = CameraHUDClock()
    let sends = [(100, false), (100, true), (199, true), (200, true), (300, false)].map { time, visible in
        clock.shouldSend(at: Double(time), visible: visible)
    }
    #expect(sends == [false, true, false, true, false])
}
