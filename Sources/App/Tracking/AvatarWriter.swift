import Foundation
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
    let engine: PackedEngine
    private let bones: [Bone]
    private let handles: [ExpressionHandle]
    private var weights: ExpressionWeights
    private let sign: Float
    private(set) var detectedHead: simd_quatf?

    init(model: VRMEntity, script: URL) throws {
        self.model = model
        guard let pose = model.pose, let head = model.humanoid.nodeIndex(for: .head),
            let hips = model.humanoid.nodeIndex(for: .hips)
        else { throw PackedEngine.Failure("Missing humanoid rest pose") }
        let anchor = pose.worldPosition(ofNode: head)
        let unit = simd_distance(anchor, pose.worldPosition(ofNode: hips))
        let present = HumanoidBone.allCases.compactMap { bone in
            model.humanoid.nodeIndex(for: bone).map { (bone.rawValue, $0) }
        }
        let (bindings, gaze) = try Self.bindings(model)
        let engine = try PackedEngine(
            script: script,
            config: [
                "bones": present.map(\.0), "bindings": bindings,
                "metrics": ["anchor": [anchor.x, anchor.y, anchor.z], "unit": unit] as [String: Any],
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

    func apply() {
        let slots = engine.slots, offsets = engine.layout.offsets
        func quaternion(_ i: Int) -> simd_quatf? {
            slots[i].isFinite ? simd_quatf(ix: slots[i], iy: slots[i + 1], iz: slots[i + 2], r: slots[i + 3]) : nil
        }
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
