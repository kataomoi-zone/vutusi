import Foundation
import RealityKit
import VRMRealityKit
import simd

@MainActor
final class AvatarWriter {
    private struct Bone {
        let node: Int
        let parentInverse, rest: simd_quatf
        let slot: Int
    }
    private let model: VRMEntity
    let capabilitySummary: String
    private let cameraSpace: AvatarCameraSpace
    let engine: PackedEngine
    private let bones: [Bone]
    private let handles: [ExpressionHandle]
    private var weights: ExpressionWeights
    private let sign: Float
    private(set) var detectedHead: simd_quatf?

    init(model: VRMEntity, script: URL, onMetrics: ((AvatarCameraSpace) -> Void)? = nil) throws {
        self.model = model
        guard let pose = model.pose, let head = model.humanoid.nodeIndex(for: .head),
            let hips = model.humanoid.nodeIndex(for: .hips)
        else { throw PackedEngine.Failure("Missing humanoid rest pose") }
        cameraSpace = AvatarCameraSpace(model: model, head: pose.worldPosition(ofNode: head), hips: pose.worldPosition(ofNode: hips))
        guard cameraSpace.unit.isFinite, cameraSpace.unit > 0 else { throw PackedEngine.Failure("Invalid avatar metrics") }
        onMetrics?(cameraSpace)
        let anchor = cameraSpace.anchor
        let present = HumanoidBone.allCases.compactMap { bone in
            model.humanoid.nodeIndex(for: bone).map { (bone.rawValue, $0) }
        }
        let (bindings, gaze) = try Self.bindings(model)
        let engine = try PackedEngine(
            script: script,
            config: [
                "bones": present.map(\.0), "bindings": bindings,
                "metrics": ["anchor": [anchor.x, anchor.y, anchor.z], "unit": cameraSpace.unit] as [String: Any],
            ])
        self.engine = engine
        capabilitySummary = engine.layout.capabilities.summary(gaze: gaze)
        bones = try present.map { name, node in
            guard let slot = engine.layout.offsets.bones[name] else {
                throw PackedEngine.Failure("Missing bone slot: \(name)")
            }
            let parent = pose.parent(ofNode: node).map { pose.worldRotation(ofNode: $0) } ?? pose.rootRotation
            return Bone(node: node, parentInverse: parent.inverse, rest: pose.worldRotation(ofNode: node), slot: slot)
        }
        sign = model.frontDirection.z < 0 ? 1 : -1
        handles = try engine.layout.targets.map { target in
            let key: ExpressionKey? =
                target.type == "custom"
                ? .custom(target.name) : ExpressionPreset(rawValue: target.name).map(ExpressionKey.preset)
            guard let key, let handle = model.expressionHandle(for: key) else {
                throw PackedEngine.Failure("Missing expression: \(target.name)")
            }
            return handle
        }
        weights = model.makeExpressionWeights()
    }

    var cameraTransform: Transform {
        let slots = engine.slots, offsets = engine.layout.offsets
        let p = offsets.position, q = offsets.quaternion
        let rotation = simd_quatf(ix: slots[q], iy: slots[q + 1], iz: slots[q + 2], r: slots[q + 3])
        return cameraSpace.transform(position: [slots[p], slots[p + 1], slots[p + 2]], rotation: rotation)
    }

    private static func bindings(_ model: VRMEntity) throws -> ([String: Any], String?) {
        let gaze: String?
        let bound: [ExpressionInfo]
        switch model.vrm {
        case .v0(let file):
            let names = Set(
                file.blendShapeMaster.blendShapeGroups.filter { !$0.binds.isEmpty }.map(\.name))
            bound = model.availableExpressions.filter { names.contains($0.name) }
            gaze = file.firstPerson.flatMap {
                switch $0.lookAtTypeName {
                case .bone: "bone"
                case .blendShape: "expression"
                case .none: nil
                }
            }
        case .v1(let file):
            // VRMKit exposes preset fields, not a keyed collection; their Codable keys are the VRM names.
            typealias Expression = VRM1.Expressions.Expression
            let presets =
                try file.expressions?.preset.map {
                    try JSONDecoder().decode([String: Expression].self, from: JSONEncoder().encode($0))
                } ?? [:]
            bound = model.availableExpressions.filter { info in
                let e =
                    switch info.key {
                    case .preset(let preset): presets[preset.rawValue]
                    case .custom(let name): file.expressions?.custom?[name]
                    }
                return e?.morphTargetBinds?.isEmpty == false || e?.materialColorBinds?.isEmpty == false
                    || e?.textureTransformBinds?.isEmpty == false
            }
            gaze = file.lookAt.map { ($0.type ?? .bone).rawValue }
        }
        return ([
            "presets": bound.compactMap { $0.preset?.rawValue },
            "customs": bound.filter { $0.preset == nil }.map(\.name),
            "lookAt": gaze == nil ? "none" : "bone",
        ], gaze)
    }

    private func write(_ q: simd_quatf, to bone: Bone) {
        let file = simd_quatf(ix: sign * q.imag.x, iy: q.imag.y, iz: sign * q.imag.z, r: q.real)
        model.pose?.setLocalRotation(bone.parentInverse * file * bone.rest, ofNode: bone.node)
    }

    private func quaternion(_ i: Int) -> simd_quatf? {
        let slots = engine.slots
        return slots[i].isFinite ? simd_quatf(ix: slots[i], iy: slots[i + 1], iz: slots[i + 2], r: slots[i + 3]) : nil
    }

    /// The bone's local rotation from the last draw, in the engine's axes rather than the model's.
    func engineRotation(of bone: HumanoidBone) -> simd_quatf? {
        engine.layout.offsets.bones[bone.rawValue].flatMap(quaternion)
    }

    func apply() {
        let slots = engine.slots, offsets = engine.layout.offsets
        for bone in bones { if let q = quaternion(bone.slot) { write(q, to: bone) } }
        detectedHead = quaternion(offsets.detectedHead)
        weights.reset()
        for (i, handle) in handles.enumerated() {
            let w = slots[offsets.expressions + i]
            if w.isFinite { weights[handle] = w }
        }
        model.setExpressions(weights)
        let pitch = slots[offsets.gaze], yaw = slots[offsets.gaze + 1]
        if pitch.isFinite && yaw.isFinite {
            model.lookAtTarget = .angles(yaw: yaw * 180 / .pi, pitch: pitch * 180 / .pi)
        }
    }

    func clearExpressions() {
        weights.reset()
        for handle in handles { weights[handle] = 0 }
        model.setExpressions(weights)
    }
}

@MainActor
struct AvatarCameraSpace {
    private let model: VRMEntity
    private let headPosition, hipsPosition: SIMD3<Float>
    private let basis: simd_quatf
    let unit: Float

    init(model: VRMEntity, head: SIMD3<Float>, hips: SIMD3<Float>) {
        self.model = model
        headPosition = head
        hipsPosition = hips
        // animovi's unit is head to hips, which on a big-headed model is a fraction of the
        // head and puts the farthest framing inside it. The height above the hips caps that,
        // scaled by its usual ratio to head-to-hips so ordinary proportions keep animovi's unit.
        // LIMITATION: ears or hair standing well above the head count as height too.
        let top = max(model.visualBounds(relativeTo: nil).max.y, head.y)
        unit = max(simd_distance(head, hips), (top - hips.y) / 1.3)
        // animovi faces +Z in both versions; VRMKit keeps the file's front direction.
        basis = model.frontDirection.z < 0 ? simd_quatf(ix: 0, iy: 1, iz: 0, r: 0) : .identity
    }

    var anchor: SIMD3<Float> { basis.inverse.act(headPosition) }

    func transform(position: SIMD3<Float>, rotation: simd_quatf) -> Transform {
        Transform(rotation: basis * rotation, translation: basis.act(position))
    }

    func legacyFraming(zoom: Double, offset: Double) -> CameraFraming {
        let top = Double(max(model.visualBounds(relativeTo: nil).max.y, headPosition.y))
        let visible = max(top - Double(hipsPosition.y), 0.1) * 1.2 / max(zoom, 0.1)
        let height = top - visible * (0.45 + offset) - Double(headPosition.y)
        let distance = visible / (2 * tan(Double(CameraFraming.fieldOfViewDegrees) * .pi / 360))
        return CameraFraming(distance: distance / Double(unit), offset: [0, height / Double(unit), 0])
    }
}
