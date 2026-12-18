import CoreGraphics
import Metal
import RealityKit
import VRMRealityKit

@MainActor
final class AvatarOcclusion {
    private let queue: MTLCommandQueue
    private let depth, horizons: MTLTexture
    private let gtao: MTLComputePipelineState
    private let composite: MTLRenderPipelineState
    private struct Slot {
        let index: Int, caster: CustomMaterial
    }
    private var meshes: [(entity: Entity, slots: [Slot])] = []

    /// The camera target's format, which the composite pipeline is built for.
    let pixelFormat: MTLPixelFormat

    init(model: GLTFEntity, queue: MTLCommandQueue, library: MTLLibrary, width: Int, height: Int, pixelFormat: MTLPixelFormat) throws {
        self.queue = queue
        self.pixelFormat = pixelFormat
        func texture(_ usage: MTLTextureUsage) throws -> MTLTexture {
            let d = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .rgba16Float, width: width, height: height, mipmapped: false)
            d.storageMode = .private
            d.usage = usage
            guard let t = queue.device.makeTexture(descriptor: d) else { throw CocoaError(.featureUnsupported) }
            return t
        }
        depth = try texture([.shaderRead, .shaderWrite, .renderTarget])
        horizons = try texture([.shaderRead, .shaderWrite])
        guard let kernel = library.makeFunction(name: "gtao") else { throw CocoaError(.featureUnsupported) }
        gtao = try queue.device.makeComputePipelineState(function: kernel)
        let blend = MTLRenderPipelineDescriptor()
        blend.vertexFunction = library.makeFunction(name: "occlusionTriangle")
        blend.fragmentFunction = library.makeFunction(name: "denoiseComposite")
        let attachment = blend.colorAttachments[0]!
        attachment.pixelFormat = pixelFormat
        // Fixed-function blending multiplies linear RGB without shader read-write access to the sRGB target.
        attachment.isBlendingEnabled = true
        attachment.sourceRGBBlendFactor = .zero
        attachment.destinationRGBBlendFactor = .sourceColor
        attachment.writeMask = [.red, .green, .blue]
        composite = try queue.device.makeRenderPipelineState(descriptor: blend)
        func collect(_ entity: Entity) throws {
            var slots: [Slot] = []
            for (index, material) in (entity.components[ModelComponent.self]?.materials ?? []).enumerated() {
                let caster: CustomMaterial
                if let source = material as? CustomMaterial {
                    let name: String
                    switch (source.writesDepth, source.program.surfaceShader.name) {
                    case (false, _): name = "omitDepth"
                    case (_, "mtoonCutoutSurface"), (_, "shadowCutoutSurface"), (_, "mtoonCutoutOutlineSurface"):
                        name = "cameraCutoutDepth"
                    default: name = "cameraDepth"
                    }
                    caster = try GLTFCustomMaterials.material(
                        copying: source, surfaceShader: .init(named: name, in: library),
                        geometryModifier: source.program.geometryModifier)
                } else {
                    let blending =
                        (material as? UnlitMaterial)?.blending ?? (material as? PhysicallyBasedMaterial)?.blending
                    guard let blending else { continue }
                    let name = if case .transparent = blending { "omitDepth" } else { "cameraStandardDepth" }
                    caster = try GLTFCustomMaterials.material(
                        surfaceShader: .init(named: name, in: library), lightingModel: .unlit)
                }
                slots.append(Slot(index: index, caster: caster))
            }
            if !slots.isEmpty { meshes.append((entity, slots)) }
            for child in entity.children { try collect(child) }
        }
        // The three-vrm outline is a back-face copy with the surface depth-write flag. Keep its extrusion.
        try collect(model)
    }

    func drawDepth(_ renderer: RealityRenderer) async throws {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            var originals: [[any Material]] = []
            defer {
                for (mesh, materials) in zip(meshes, originals) { mesh.entity.components[ModelComponent.self]?.materials = materials }
            }
            for mesh in meshes {
                guard var materials = mesh.entity.components[ModelComponent.self]?.materials else {
                    c.resume(throwing: CocoaError(.fileReadCorruptFile)); return
                }
                originals.append(materials)
                for slot in mesh.slots {
                    guard materials.indices.contains(slot.index) else { c.resume(throwing: CocoaError(.fileReadCorruptFile)); return }
                    let material = materials[slot.index]
                    var caster = slot.caster
                    if let m = material as? CustomMaterial { caster.custom = m.custom }
                    else if let live = standardDepthMaterial(material, template: caster, shadow: false) { caster = live }
                    else { c.resume(throwing: CocoaError(.fileReadCorruptFile)); return }
                    materials[slot.index] = caster
                }
                mesh.entity.components[ModelComponent.self]?.materials = materials
            }
            do {
                try renderer.drawPackedDepth(to: depth, onComplete: { _ in c.resume() })
            } catch { c.resume(throwing: error) }
        }
    }

    func commands(for color: MTLTexture, strength: Float) throws -> MTLCommandBuffer {
        guard let cmd = queue.makeCommandBuffer(), let compute = cmd.makeComputeCommandEncoder() else {
            throw CocoaError(.featureUnsupported)
        }
        var focal = Float(depth.height) / (2 * tan(CameraFraming.fieldOfViewDegrees * .pi / 360))
        var value = strength
        compute.setComputePipelineState(gtao)
        compute.setTexture(depth, index: 0)
        compute.setTexture(horizons, index: 1)
        compute.setBytes(&focal, length: 4, index: 0)
        compute.dispatchThreads(.init(width: depth.width, height: depth.height, depth: 1),
                                threadsPerThreadgroup: .init(width: 8, height: 8, depth: 1))
        compute.endEncoding()
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = color
        pass.colorAttachments[0].loadAction = .load
        pass.colorAttachments[0].storeAction = .store
        guard let blend = cmd.makeRenderCommandEncoder(descriptor: pass) else { throw CocoaError(.featureUnsupported) }
        blend.setRenderPipelineState(composite)
        blend.setFragmentTexture(depth, index: 0)
        blend.setFragmentTexture(horizons, index: 1)
        blend.setFragmentBytes(&focal, length: 4, index: 0)
        blend.setFragmentBytes(&value, length: 4, index: 1)
        blend.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        blend.endEncoding()
        return cmd
    }
}
