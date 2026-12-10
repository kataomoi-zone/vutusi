import CoreImage
import Foundation
import Metal
import RealityKit
import VRMRealityKit

// Run scripts/build-web.sh first, then posecheck <engine.js> <out-dir> <model.vrm>…
private func poses() -> [(String, [String: Any])] {
    func face(_ q: simd_quatf, gaze: Float = 0, scores: [String: Float] = [:]) -> [String: Any] {
        ["rotation": q.components, "gaze": ["x": gaze, "y": 0], "blendshapes": scores]
    }
    func arm(_ flex: Float) -> [String: Any] { ["upper": [0, 0, 0, 1], "elbowFlex": flex] }
    let fingers = Dictionary(uniqueKeysWithValues: ["thumb", "index", "middle", "ring", "pinky"].map { ($0, ["curl": 1, "spread": 0]) })
    return [
        ("head-yaw-left-30", ["face": face(quat(Euler(x: 0, y: 0.5236, z: 0)))]),
        ("head-pitch-up-roll-left", ["face": face(quat(Euler(x: 0.35, y: 0, z: 0.35)))]),
        ("right-arm-out", ["body": ["rightArm": arm(0)]]),
        ("right-elbow-forward", ["body": ["rightArm": arm(.pi / 2)]]),
        ("left-fist", ["body": ["leftArm": arm(0), "rightArm": arm(0)], "leftHand": ["fingers": fingers]]),
        ("blink-left-mouth-open", ["face": face(.identity, gaze: 1, scores: ["eyeBlinkLeft": 1, "jawOpen": 1])]),
        ("spine-yaw-left", ["body": ["torso": quat(Euler(x: 0, y: 0.5, z: 0)).components]]),
        ("spine-lean", ["body": ["torso": quat(Euler(x: 0, y: 0, z: 0.3)).components]])
    ]
}

let width = 640, height = 360

@MainActor
func run() async throws {
    let args = CommandLine.arguments
    let outDir = URL(fileURLWithPath: args[2], isDirectory: true)
    try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
    let device = MTLCreateSystemDefaultDevice()!
    let descriptor = MTLTextureDescriptor.texture2DDescriptor(
        pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
    descriptor.usage = [.renderTarget, .shaderRead, .shaderWrite]
    descriptor.storageMode = .shared

    for path in args.dropFirst(3) {
        let url = URL(fileURLWithPath: path)
        let label = url.deletingPathExtension().lastPathComponent
        for (name, frame) in poses() {
            let model = try await VRMEntityLoader(withURL: url, outputColorSpace: .sRGB, compensatesToneMapping: false).loadEntity()
            model.isAutomaticUpdateEnabled = false
            model.update(deltaTime: 0)
            let writer = try AvatarWriter(model: model, script: URL(fileURLWithPath: args[1]))
            var settings = TrackingSettings()
            settings.smoothing = 0
            try writer.engine.observe(epoch: 1, seq: 1, frame: PackedEngine.json(frame), timestamp: 0)
            try writer.engine.draw(now: 1, dt: 1 / 30, settings: settings.json())
            writer.apply()
            model.update(deltaTime: 1.0 / 30)

            for bone: HumanoidBone in [.spine, .head, .rightUpperArm, .rightLowerArm] {
                if let node = model.humanoid.node(for: bone) { print(label, name, bone.rawValue, node.orientation(relativeTo: nil).vector) }
            }
            let renderer = try RealityRenderer()
            renderer.cameraSettings.isToneMappingEnabled = false
            renderer.cameraSettings.colorBackground = .color(CGColor(gray: 0.3, alpha: 1))
            renderer.entities.append(model)
            var cameraComponent = PerspectiveCameraComponent(near: 0.01, far: 100, fieldOfViewInDegrees: 40)
            cameraComponent.fieldOfViewOrientation = .vertical
            let camera = Entity()
            camera.components.set(cameraComponent)
            let hips = model.humanoid.node(for: .hips)?.position(relativeTo: nil) ?? [0, 0.9, 0]
            let top = model.visualBounds(relativeTo: nil).max.y
            let target = SIMD3<Float>(0, (top + hips.y) / 2, 0)
            let distance = (top - hips.y) * 1.6 / 2 / tan(20 * .pi / 180)
            camera.look(at: target, from: target + model.frontDirection * distance, relativeTo: nil)
            renderer.entities.append(camera)
            renderer.activeCamera = camera

            let texture = device.makeTexture(descriptor: descriptor)!
            let output = try RealityRenderer.CameraOutput(.singleProjection(colorTexture: texture))
            try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
                do {
                    try renderer.updateAndRender(deltaTime: 1.0 / 30, cameraOutput: output, onComplete: { _ in done.resume() })
                } catch {
                    done.resume(throwing: error)
                }
            }
            let image = CIImage(mtlTexture: texture)!.oriented(.downMirrored)
            let png = outDir.appendingPathComponent("\(label)-\(name).png")
            try CIContext().writePNGRepresentation(
                of: image, to: png, format: .BGRA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
            print("wrote \(png.lastPathComponent)")
        }
    }
}

try await run()
