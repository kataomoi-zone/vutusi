// Port of animovi's TrackingBridge (src/lib/vrm/tracking-bridge.ts) from three-vrm
// to VRMKit. Copyright (c) motoki317, MIT License; see web-src/animovi/LICENSE.

import Foundation
import VRMRealityKit
import simd

/// What the user can turn off. `body` is the torso; `hands` carries the arms with the
/// hands, as raising a hand moves the whole arm.
enum TrackingPart: String, CaseIterable {
    case face, body, hands
}

/// Poses a VRM from the tracking worker's solver output, smoothing every value.
///
/// The solvers speak in rotations of three-vrm's normalized bones: identity at rest,
/// in the VRM 0.x frame. VRMKit poses the raw nodes in the file's own frame, so each
/// rotation `n` is first turned into the file's frame (VRM 1.0 faces the other way),
/// then re-expressed against the node's rest as `parentRest⁻¹ · n · rest`, as three-vrm
/// and VRMKit's own VRMA retargeting do.
@MainActor
final class TrackingApplier {
    /// animovi's default.
    static let defaultSmoothing: Float = 0.5
    /// 0 (none) to 1. Filter responsiveness is 1 - smoothing, at least 0.1.
    var smoothing = defaultSmoothing
    /// Parts left out are eased to rest instead of following the camera.
    var trackedParts = Set(TrackingPart.allCases)
    /// The head turn that reads as facing front: a camera above, below or beside the
    /// screen sees a user who faces it turned by this much. Roll is not used, since a
    /// camera rarely sits tilted.
    /// LIMITATION: subtracting Euler angles is exact only for one axis at a time; compose
    /// quaternions if a camera far off in both pitch and yaw turns the head wrongly.
    var headOffset = PitchYawRoll(pitch: 0, yaw: 0, roll: 0)
    private var seesFace = false

    /// How long a part that drops out keeps its last detected pose before easing to rest.
    /// Detection flickers for a frame or a few (a hand at the edge of the view, a face
    /// turning away); easing toward rest at each miss would shake the avatar.
    private static let holdTime: Duration = .milliseconds(500)
    private var lastSeen: [String: (value: Any, at: ContinuousClock.Instant)] = [:]
    private var winkingEye: Side?

    private let model: VRMEntity
    private let facesNegativeZ: Bool
    private var rest: [HumanoidBone: (node: Int, world: simd_quatf, parentWorld: simd_quatf)] = [:]
    private var filters: [String: Float] = [:]

    // Eye and mouth values ignore the smoothing setting, so they stay responsive. Eyelids
    // get less: open eyes can read near the edge of the blink range, where noise would
    // make the lids tremble, and 0.5 still closes a blink most of the way within its two
    // or three frames.
    private static let fixedResponsiveness: [String: Float] = [
        "gazeX": 0.9, "gazeY": 0.9, "aa": 0.9, "oh": 0.9, "ou": 0.9, "happy": 0.9,
        "blinkLeft": 0.5, "blinkRight": 0.5,
    ]
    private static let minResponsiveness: Float = 0.1
    /// Upper-arm roll for the arms-down pose, 72° below horizontal.
    private static let armsDownRoll: Float = .pi / 2.5

    init(model: VRMEntity) {
        self.model = model
        facesNegativeZ = model.frontDirection.z < 0
        guard let pose = model.pose else { return }
        for bone in HumanoidBone.allCases {
            guard let node = model.humanoid.nodeIndex(for: bone) else { continue }
            let parentWorld = pose.parent(ofNode: node).map { pose.worldRotation(ofNode: $0) } ?? pose.rootRotation
            rest[bone] = (node, pose.worldRotation(ofNode: node), parentWorld)
        }
    }

    /// `faceMetrics` are the worker's face ratios by name, empty without a face.
    func update(_ result: HolisticResult, faceMetrics: [String: Float] = [:]) {
        var result = result
        var faceMetrics = faceMetrics
        seesFace = result.face != nil && trackedParts.contains(.face)
        // Kept apart from the head's own filter, which follows the offset and eases to rest
        // without a face, so the reading does not depend on either.
        if seesFace, let head = result.face?.head { _ = smooth("detectedHead", head.euler) }

        // A part missed for a moment keeps its last detection (see holdTime).
        let now = ContinuousClock.now
        result.face = held("face", result.face, now: now)
        // After the hold, so a held face takes a new offset at once; before the face may be
        // replaced by its rest, which stays straight ahead.
        result.face?.head.pitch -= headOffset.pitch
        result.face?.head.yaw -= headOffset.yaw
        faceMetrics = held("faceMetrics", faceMetrics.isEmpty ? nil : faceMetrics, now: now) ?? [:]
        let pose = result.pose
        result.pose = PoseResult(
            spine: held("spine", pose.map(\.spine).flatMap { Self.isMisread($0) ? nil : $0 }, now: now)
                ?? PoseResult.rest.spine,
            leftArm: held("leftArm", pose?.leftArm, now: now),
            rightArm: held("rightArm", pose?.rightArm, now: now))
        result.leftHand = held("leftHand", result.leftHand, now: now)
        result.rightHand = held("rightHand", result.rightHand, now: now)

        if !trackedParts.contains(.face) {
            result.face = .rest
            faceMetrics = [:]
        }
        if !trackedParts.contains(.body) {
            result.pose?.spine = PoseResult.rest.spine
        }
        if !trackedParts.contains(.hands) {
            // No arms detected lowers them; open hands relax the fingers.
            result.pose?.leftArm = nil
            result.pose?.rightArm = nil
            (result.leftHand, result.rightHand) = (.rest, .rest)
        }

        // A part gone for longer than the hold follows its rest values through the same
        // filters, so it eases back to neutral instead of freezing in its last pose.
        applyFace(result.face ?? .rest, metrics: result.face == nil ? [:] : faceMetrics)
        applyPose(result.pose ?? .rest)
        for (side, hand, arm) in [
            (Side.left, result.leftHand, result.pose?.leftArm),
            (Side.right, result.rightHand, result.pose?.rightArm),
        ] {
            let hand = hand ?? .rest
            applyFingers(side, hand)
            if let frame = hand.wristFrame, let arm {
                applyWrist(side, frame, arm)
            } else {
                setBone(side == .left ? .leftHand : .rightHand, smooth("\(side.rawValue)Hand", Euler(x: 0, y: 0, z: 0)))
            }
        }
    }

    /// `value` when detected; otherwise the last detected one while within `holdTime`.
    private func held<T>(_ key: String, _ value: T?, now: ContinuousClock.Instant) -> T? {
        if let value {
            lastSeen[key] = (value, now)
            return value
        }
        guard let last = lastSeen[key], now - last.at < Self.holdTime else { return nil }
        return last.value as? T
    }

    // MARK: Face

    /// The head turn the camera reads now, smoothed and before `headOffset`; nil while no
    /// face is detected.
    var detectedHead: PitchYawRoll? {
        guard seesFace, let pitch = filters["detectedHead_x"], let yaw = filters["detectedHead_y"] else { return nil }
        return PitchYawRoll(pitch: pitch, yaw: yaw, roll: 0)
    }

    private func applyFace(_ face: FaceResult, metrics: [String: Float]) {
        setBone(.head, smooth("head", face.head.euler))
        // Gaze in [-1, 1] turns the eyes at most 30°; +x is toward the avatar's left, +y up.
        let yaw = smooth("gazeX", face.eyes.gazeX) * 30
        let pitch = smooth("gazeY", face.eyes.gazeY) * 30
        model.lookAtTarget = .angles(yaw: yaw, pitch: pitch)
        var weights: [String: Float] = ["happy": face.mouth.smile]
        if metrics.isEmpty {
            // A wink seen before the face went away is not one when it comes back.
            winkingEye = nil
            weights["blinkLeft"] = face.eyes.leftBlink
            weights["blinkRight"] = face.eyes.rightBlink
            weights["aa"] = face.mouth.open
            // Only the metrics give these; without them they would keep their last weight.
            weights["oh"] = 0
            weights["ou"] = 0
        } else {
            weights.merge(expressions(from: metrics)) { $1 }
        }
        model.setExpressions(Dictionary(uniqueKeysWithValues: weights.compactMap { name, value in
            ExpressionPreset(rawValue: name).map { (ExpressionKey.preset($0), CGFloat(smooth(name, value))) }
        }))
    }

    /// Blinks and mouth shapes from the worker's face metrics (web-src/worker.ts), which,
    /// unlike animovi's image-space distances, hold at any distance to the camera and
    /// tell one eye from the other and a rounded mouth from an open one.
    ///
    /// The ranges come from one user holding each state: eyes read
    /// about 0.35 open and 0.20 closed, since the landmarks never meet. The mouth reads
    /// 0.56 wide at rest, 0.32 to 0.42 rounded and 0.72 to 0.86 smiling. The solver's own
    /// smile is a share of the image width, which a face at desk distance never reaches.
    /// LIMITATION: fixed ranges for every face; adaptive calibration if they prove personal.
    private func expressions(from metrics: [String: Float]) -> [String: Float] {
        func scale(_ name: String, from low: Float, to high: Float) -> Float {
            min(max(((metrics[name] ?? 0) - low) / (high - low), 0), 1)
        }
        var blinkLeft = 1 - scale("eyeLeft", from: 0.21, to: 0.30)
        var blinkRight = 1 - scale("eyeRight", from: 0.21, to: 0.30)
        // The face model pulls the open eye half shut along with a winking one (0.26
        // against 0.20), so a clear gap between the eyes is read as a wink outright. Open
        // eyes differ by up to about 0.04, so a wink starts above 0.05 and lasts until the
        // gap falls below 0.04, and noise around one threshold does not blink an eye.
        let gap = (metrics["eyeLeft"] ?? 0) - (metrics["eyeRight"] ?? 0)
        if abs(gap) > 0.05 {
            winkingEye = gap > 0 ? .right : .left
        } else if abs(gap) < 0.04 || (gap > 0) != (winkingEye == .right) {
            winkingEye = nil
        }
        switch winkingEye {
        case .right: (blinkLeft, blinkRight) = (0, 1)
        case .left: (blinkLeft, blinkRight) = (1, 0)
        case nil: break
        }

        let open = scale("mouthOpen", from: 0.05, to: 0.40)
        let round = 1 - scale("mouthWidth", from: 0.40, to: 0.52)
        return [
            "blinkLeft": blinkLeft,
            "blinkRight": blinkRight,
            "aa": open * (1 - round),
            "oh": open * round,
            "ou": (1 - open) * round,
            // A model's happy face usually narrows the eyes too, so it starts above a mouth
            // that is merely widened (up to 0.70) and is full only at a clear smile.
            "happy": scale("mouthWidth", from: 0.70, to: 0.86),
        ]
    }

    // MARK: Body

    /// A seated user never tilts the shoulders past 0.5 rad or turns the torso as far as
    /// the solver's yaw cap (π/4, a profile turn). When the face leaves the frame,
    /// MediaPipe still reports shoulders at made-up positions that read as either; such a
    /// frame counts as no torso detected instead of throwing it sideways.
    private static func isMisread(_ spine: PitchYawRoll) -> Bool {
        abs(spine.roll) > 0.5 || abs(spine.yaw) > 0.78
    }

    private func applyPose(_ pose: PoseResult) {
        setBone(.spine, smooth("spine", pose.spine.euler))
        if let arm = pose.leftArm {
            setBone(.leftUpperArm, smooth("leftUpperArm", arm.shoulder))
            setBone(.leftLowerArm, smooth("leftLowerArm", arm.elbow))
        } else {
            applyDefaultArms(left: true, right: false)
        }
        if let arm = pose.rightArm {
            setBone(.rightUpperArm, smooth("rightUpperArm", arm.shoulder))
            setBone(.rightLowerArm, smooth("rightLowerArm", arm.elbow))
        } else {
            applyDefaultArms(left: false, right: true)
        }
    }

    private func applyDefaultArms(left: Bool, right: Bool) {
        if left {
            setBone(.leftUpperArm, smooth("leftUpperArm", Euler(x: 0, y: 0, z: Self.armsDownRoll)))
            setBone(.leftLowerArm, smooth("leftLowerArm", Euler(x: 0, y: 0, z: 0)))
        }
        if right {
            setBone(.rightUpperArm, smooth("rightUpperArm", Euler(x: 0, y: 0, z: -Self.armsDownRoll)))
            setBone(.rightLowerArm, smooth("rightLowerArm", Euler(x: 0, y: 0, z: 0)))
        }
    }

    // MARK: Hands

    enum Side: String { case left, right }

    /// Normalized finger bones extend along X, so curl rotates about Z and spread about Y.
    /// Left fingers extend toward +X in the solver frame and right ones toward -X, hence
    /// the side sign. Curl spreads over three joints so a full curl makes a fist.
    private func applyFingers(_ side: Side, _ hand: HandResult) {
        let sideSign: Float = side == .left ? 1 : -1
        let fingers: [(name: String, value: HandResult.Finger, bones: [HumanoidBone?])] = [
            // animovi's three-vrm names the thumb joints Metacarpal/Proximal/Distal and drives
            // Proximal and Distal; it never reaches the pinky, whose bones are named "Little".
            ("thumb", hand.thumb, side == .left
                ? [.leftThumbProximal, nil, .leftThumbDistal] : [.rightThumbProximal, nil, .rightThumbDistal]),
            ("index", hand.index, side == .left
                ? [.leftIndexProximal, .leftIndexIntermediate, .leftIndexDistal]
                : [.rightIndexProximal, .rightIndexIntermediate, .rightIndexDistal]),
            ("middle", hand.middle, side == .left
                ? [.leftMiddleProximal, .leftMiddleIntermediate, .leftMiddleDistal]
                : [.rightMiddleProximal, .rightMiddleIntermediate, .rightMiddleDistal]),
            ("ring", hand.ring, side == .left
                ? [.leftRingProximal, .leftRingIntermediate, .leftRingDistal]
                : [.rightRingProximal, .rightRingIntermediate, .rightRingDistal]),
            ("pinky", hand.pinky, side == .left
                ? [.leftLittleProximal, .leftLittleIntermediate, .leftLittleDistal]
                : [.rightLittleProximal, .rightLittleIntermediate, .rightLittleDistal]),
        ]
        let joints: [(curl: Float, spread: Float)] = [(0.5, 1), (0.5, 0), (0.4, 0)]
        let key = "\(side.rawValue)Finger"
        for finger in fingers {
            let curl = smooth("\(key)\(finger.name)Curl", finger.value.curl)
            let spread = smooth("\(key)\(finger.name)Spread", finger.value.spread)
            for (bone, joint) in zip(finger.bones, joints) {
                guard let bone else { continue }
                setBone(bone, Euler(
                    x: 0,
                    y: sideSign * spread * (.pi / 6) * joint.spread,
                    z: sideSign * curl * .pi * joint.curl))
            }
        }
    }

    /// Turns the T-pose hand frame onto the detected one, then removes the arm chain:
    /// hand local = (shoulder · elbow)⁻¹ · target.
    private func applyWrist(_ side: Side, _ frame: HandResult.WristFrame, _ arm: PoseResult.Arm) {
        let restAxis = SIMD3<Float>(side == .left ? -1 : 1, 0, 0)
        // Palms down at T-pose. A model resting with palms forward or inward needs another axis.
        let restNormal = SIMD3<Float>(0, -1, 0)
        let target = rotation(from: (restAxis, restNormal), to: (frame.handAxis.simd, frame.palmNormal.simd))
        let chain = quat(arm.shoulder) * quat(arm.elbow)
        let local = euler(chain.inverse * target)
        let bone: HumanoidBone = side == .left ? .leftHand : .rightHand
        setBone(bone, smooth("\(side.rawValue)Hand", local))
    }

    // MARK: Writing

    /// Writes a solver-frame normalized rotation onto the bone's node.
    private func setBone(_ bone: HumanoidBone, _ angles: Euler) {
        guard let rest = rest[bone], let pose = model.pose else { return }
        var normalized = quat(angles)
        if !facesNegativeZ {
            // VRM 1.0 faces +Z: the same rotation seen after a half turn about Y.
            normalized = simd_quatf(ix: -normalized.imag.x, iy: normalized.imag.y, iz: -normalized.imag.z, r: normalized.real)
        }
        pose.setLocalRotation(rest.parentWorld.inverse * normalized * rest.world, ofNode: rest.node)
    }

    // MARK: Smoothing

    private func smooth(_ key: String, _ value: Float) -> Float {
        guard let estimate = filters[key] else {
            filters[key] = value
            return value
        }
        let responsiveness = Self.fixedResponsiveness[key] ?? max(Self.minResponsiveness, 1 - smoothing)
        let next = estimate + responsiveness * (value - estimate)
        filters[key] = next
        return next
    }

    private func smooth(_ key: String, _ angles: Euler) -> Euler {
        Euler(x: smooth("\(key)_x", angles.x), y: smooth("\(key)_y", angles.y), z: smooth("\(key)_z", angles.z))
    }
}

// MARK: - Rotation math (animovi src/lib/math/quaternion.ts)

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
