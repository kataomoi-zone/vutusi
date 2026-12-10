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
            var framing: CameraFraming?
            var follow: CameraFollowSettings?
            var recenter: Bool?
            var expected: [Float?]?
        }
        struct Camera: Decodable {
            struct Poles: Decodable { let minPolarAngle, maxPolarAngle: Double }
            struct Lens: Decodable { let fov: Float }
            struct Control: Decodable { let key: String; let min, max, step, initial: Double }
            let cameraFollowModes: [CameraFollowMode]
            let DEFAULT_CAMERA_FOLLOW: CameraFollowMode
            let followControls: [Control]
            let DEFAULT_FRAMING: CameraFraming
            let MIN_DISTANCE, MAX_DISTANCE: Double
            let polarLimits: Poles
            let lens: Lens
        }
        let camera: Camera
        var config: String
        var events: [Event]
    }
    let data = try Data(contentsOf: root.appendingPathComponent("build/engine-replay.json"))
    let replay = try JSONDecoder().decode(Replay.self, from: data)
    let camera = replay.camera
    #expect(CameraFraming() == camera.DEFAULT_FRAMING)
    #expect(CameraFraming.distances == camera.MIN_DISTANCE...camera.MAX_DISTANCE)
    #expect(CameraFraming.poles == camera.polarLimits.minPolarAngle...camera.polarLimits.maxPolarAngle)
    #expect(CameraFraming.fieldOfViewDegrees == camera.lens.fov)
    #expect(CameraFollowMode.allCases == camera.cameraFollowModes)
    let defaults = CameraFollowSettings()
    #expect(defaults.cameraFollow == camera.DEFAULT_CAMERA_FOLLOW)
    for (key, control, initial) in [
        ("positionSmoothing", CameraFollowSettings.position, defaults.positionSmoothing),
        ("angleSmoothing", CameraFollowSettings.angle, defaults.angleSmoothing),
    ] {
        let pinned = try #require(camera.followControls.first { $0.key == key })
        #expect(control.range == pinned.min...pinned.max)
        #expect(control.step == pinned.step)
        #expect(initial == pinned.initial)
    }
    let config = try #require(try JSONSerialization.jsonObject(with: Data(replay.config.utf8)) as? [String: Any])
    let engine = try PackedEngine(script: engineScript, config: config)
    for event in replay.events {
        if event.recenter == true {
            try engine.recenter()
        } else if let epoch = event.epoch, let seq = event.seq, let frame = event.frame {
            try engine.observe(epoch: epoch, seq: seq, frame: frame, timestamp: event.time)
        } else {
            let json = try event.framing.map { framing in
                try TrackingSettings(framing: framing, follow: #require(event.follow)).json()
            }
            try engine.draw(now: event.time, dt: try #require(event.dt), settings: json)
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
    #expect(json?["aspect"] as? Double == 1280.0 / 720.0)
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

@Test func orbitMirrorsOnlyHorizontalMovementAndClampsAtThePoles() {
    var normal = CameraFraming(), mirrored = normal
    normal.orbit(dx: 25, dy: 100, height: 100, mirrored: false)
    mirrored.orbit(dx: 25, dy: 100, height: 100, mirrored: true)
    #expect(abs(normal.azimuth + .pi / 2) < 1e-10)
    #expect(mirrored.azimuth == -normal.azimuth)
    #expect(normal.polar == CameraFraming.poles.lowerBound && mirrored.polar == normal.polar)
    normal.orbit(dx: 0, dy: -100, height: 100, mirrored: false)
    #expect(normal.polar == CameraFraming.poles.upperBound)
    normal.dolly(by: 0.001)
    #expect(normal.distance == CameraFraming.distances.lowerBound)
    normal.dolly(by: 1000)
    #expect(normal.distance == CameraFraming.distances.upperBound)
}

@Test func framingValidatesSavedValuesBeforeUse() throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    for (key, value): (String, Any) in [("offset", [1, 2]), ("offset", [1, 2, 3, 4]), ("azimuth", "nan"),
                                        ("polar", Double.pi), ("polar", 0), ("distance", -1)] {
        var fields: [String: Any] = ["azimuth": 0.4, "polar": 1, "distance": 2, "offset": [0, 0, 0]]
        fields[key] = value
        defaults.set(try JSONSerialization.data(withJSONObject: fields), forKey: "cameraFraming")
        #expect(CameraFraming.load(defaults) == CameraFraming())
    }
    let outsideSlider = CameraFraming(azimuth: 0.4, polar: 0.01, distance: 10, offset: [1, 2, 3])
    outsideSlider.save(defaults)
    #expect(CameraFraming.load(defaults) == outsideSlider)
}

@Test func cameraFollowPreferencesReachTheEngine() throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    #expect(CameraFollowSettings.load(defaults) == CameraFollowSettings())
    for mode in CameraFollowMode.allCases {
        let follow = CameraFollowSettings(cameraFollow: mode, positionSmoothing: 0, angleSmoothing: 2)
        follow.save(defaults)
        let saved = CameraFollowSettings.load(defaults)
        #expect(saved == follow)
        let settings = try TrackingSettings(follow: saved).json()
        let json = try #require(try JSONSerialization.jsonObject(with: Data(settings.utf8)) as? [String: Any])
        #expect(json["cameraFollow"] as? String == mode.rawValue)
        #expect(json["positionSmoothing"] as? Double == follow.positionSmoothing)
        #expect(json["angleSmoothing"] as? Double == follow.angleSmoothing)
    }
    CameraFollowSettings(positionSmoothing: -1).save(defaults)
    #expect(CameraFollowSettings.load(defaults) == CameraFollowSettings())
}
