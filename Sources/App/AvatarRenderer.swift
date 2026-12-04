import CoreGraphics
import CoreVideo
import Foundation
import ImageIO
import Metal
import RealityKit
import VRMRealityKit
import os

private let logger = Logger(subsystem: logSubsystem, category: "AvatarRenderer")

/// How much of the model the camera shows.
struct Framing: Equatable {
    /// 1 shows from the top of the model down to the hips; 0.5 about the full body for
    /// grown-up proportions, higher values close in on the face.
    var zoom: Float = 1
    /// Moves the model up (positive) or down in the frame, in frame heights.
    var offset: Float = 0
}

/// The light MToon shades the model with.
struct Light: Equatable {
    /// Degrees from straight in front of the model: positive comes from the viewer's right.
    var azimuth: Float = 15
    /// Degrees above the horizon.
    var elevation: Float = 25
    /// sRGB components.
    var color: [Float] = [1, 1, 1]
    var intensity: Float = 1
}

/// Draws the avatar offscreen into IOSurface-backed BGRA pixel buffers, the format the
/// Camera Extension streams, at a fixed rate while running.
@MainActor
final class AvatarRenderer {
    private static let fieldOfViewDegrees: Float = 30

    private let device: MTLDevice
    private let renderer: RealityRenderer
    private let camera = Entity()
    private let pool: CVPixelBufferPool
    private var model: VRMEntity?
    private var applier: TrackingApplier?
    /// 0 (none) to 1; see TrackingApplier.smoothing.
    var smoothing = TrackingApplier.defaultSmoothing {
        didSet { applier?.smoothing = smoothing }
    }
    var trackedParts = Set(TrackingPart.allCases) {
        didSet { applier?.trackedParts = trackedParts }
    }
    /// See TrackingApplier.headOffset.
    var headOffset = PitchYawRoll(pitch: 0, yaw: 0, roll: 0) {
        didSet { applier?.headOffset = headOffset }
    }
    /// See TrackingApplier.detectedHead.
    var detectedHead: PitchYawRoll? { applier?.detectedHead }
    private var stats = TrackingStats()
    /// The newest tracking result not yet rendered: when it arrived, and the page's latency.
    private var unrenderedResult: (arrived: ContinuousClock.Instant, pageMs: Double)?
    private var timer: Timer?
    private var frameInFlight = false
    private let onFrame: @Sendable (CVPixelBuffer) -> Void
    private let commandQueue: MTLCommandQueue
    /// The background image scaled to the frame, copied into each frame before the model.
    private var backgroundTexture: MTLTexture?

    var framing = Framing() {
        didSet { if let model { frame(model) } }
    }

    var light = Light() {
        didSet { if let model { shade(model) } }
    }

    private let width = Int(CameraIdentifiers.width)
    private let height = Int(CameraIdentifiers.height)

    init(onFrame: @escaping @Sendable (CVPixelBuffer) -> Void) throws {
        let attributes: NSDictionary = [
            kCVPixelBufferWidthKey: Int(CameraIdentifiers.width),
            kCVPixelBufferHeightKey: Int(CameraIdentifiers.height),
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as NSDictionary,
            kCVPixelBufferMetalCompatibilityKey: true,
        ]
        var pool: CVPixelBufferPool?
        CVPixelBufferPoolCreate(kCFAllocatorDefault, nil, attributes, &pool)
        guard let device = MTLCreateSystemDefaultDevice(), let commandQueue = device.makeCommandQueue(), let pool else {
            throw CocoaError(.featureUnsupported)
        }
        self.onFrame = onFrame
        self.device = device
        self.commandQueue = commandQueue
        self.pool = pool
        renderer = try RealityRenderer()
        // Colors as they are: MToon is drawn for the camera image, not a photographic scene.
        renderer.cameraSettings.isToneMappingEnabled = false

        var cameraComponent = PerspectiveCameraComponent(
            near: 0.01, far: 100, fieldOfViewInDegrees: Self.fieldOfViewDegrees)
        cameraComponent.fieldOfViewOrientation = .vertical
        camera.components.set(cameraComponent)
        renderer.entities.append(camera)
        renderer.activeCamera = camera
    }

    /// Bumped by every load and unload, so a load that finishes after a later one began
    /// is dropped instead of replacing the newer model.
    private var loadGeneration = 0

    func load(_ url: URL) async throws {
        loadGeneration += 1
        let generation = loadGeneration
        // Off the main actor: reading and rewriting a large model would stall the frames.
        let data = try await Task.detached { try bakeEmissiveStrength(Data(contentsOf: url)) }.value
        let model = try await VRMEntityLoader(
            withData: data, rootDirectory: url.deletingLastPathComponent(),
            outputColorSpace: .sRGB, compensatesToneMapping: false
        ).loadEntity()
        guard generation == loadGeneration else { return }
        model.isAutomaticUpdateEnabled = false
        shade(model)
        model.update(deltaTime: 0)

        if let old = self.model { renderer.entities.remove(old) }
        renderer.entities.append(model)
        self.model = model
        applier = TrackingApplier(model: model)
        applier?.smoothing = smoothing
        applier?.trackedParts = trackedParts
        applier?.headOffset = headOffset
        frame(model)
        logger.info("loaded \(url.lastPathComponent, privacy: .public)")
    }

    func unload() {
        loadGeneration += 1
        if let model { renderer.entities.remove(model) }
        model = nil
        applier = nil
    }

    /// Poses the model from a tracking result; the next rendered frame shows it.
    func apply(_ result: HolisticResult, faceMetrics: [String: Float], jsLatencyMs: Double) {
        applier?.update(result, faceMetrics: faceMetrics)
        unrenderedResult = (.now, jsLatencyMs)
        stats.record(result, faceMetrics: faceMetrics, settings: settingsSummary)
    }

    /// The settings that change how tracking moves the avatar, for the log.
    private var settingsSummary: String {
        let degrees = { (radians: Float) in Int((radians * 180 / .pi).rounded()) }
        return String(format: "smoothing %.2f", smoothing)
            + " follow \(trackedParts.map(\.rawValue).sorted().joined(separator: ","))"
            + " front pitch \(degrees(headOffset.pitch))° yaw \(degrees(headOffset.yaw))°"
    }

    func setRunning(_ running: Bool) {
        guard running != (timer != nil) else { return }
        timer?.invalidate()
        timer = nil
        guard running else { return }
        // Not the idle time since the last run, which would count into the first rate logged.
        stats = TrackingStats()
        let interval = 1.0 / Double(CameraIdentifiers.frameRate)
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.renderFrame(deltaTime: interval) }
        }
        // Common modes, so frames keep flowing while the menu bar menu is open.
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    /// A solid background, as sRGB components.
    func setBackground(red: Float, green: Float, blue: Float) {
        backgroundTexture = nil
        renderer.cameraSettings.colorBackground = .color(Self.background(red: red, green: green, blue: blue))
    }

    /// An image background, scaled to fill the frame and cropped.
    func setBackgroundImage(_ url: URL) throws {
        // Made as a full-size "thumbnail", the one way ImageIO applies the photo's EXIF
        // orientation; the plain image comes out sideways for a phone photo.
        let upright: NSDictionary = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
        ]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, upright) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let context = CGContext(
            data: &bytes, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
        let scale = max(CGFloat(width) / CGFloat(image.width), CGFloat(height) / CGFloat(image.height))
        let size = CGSize(width: CGFloat(image.width) * scale, height: CGFloat(image.height) * scale)
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(
            x: (CGFloat(width) - size.width) / 2, y: (CGFloat(height) - size.height) / 2,
            width: size.width, height: size.height))

        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
        guard let texture = device.makeTexture(descriptor: descriptor) else { throw CocoaError(.featureUnsupported) }
        texture.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: bytes, bytesPerRow: width * 4)
        backgroundTexture = texture
        // Draw over what the target already holds: the image, copied in each frame.
        renderer.cameraSettings.colorBackground = .outputTexture()
    }

    private func shade(_ model: VRMEntity) {
        // Where the light comes from, in the model's frame: its front, the viewer's right
        // (the model's left), and up. MToon takes the direction from the surface toward
        // the light, so the source direction goes in as is.
        let front = model.frontDirection
        let up = SIMD3<Float>(0, 1, 0)
        let right = cross(up, front)
        let azimuth = light.azimuth * .pi / 180, elevation = light.elevation * .pi / 180
        let source = front * cos(azimuth) * cos(elevation) + right * sin(azimuth) * cos(elevation) + up * sin(elevation)
        model.setMToonLightDirection(normalize(source))
        let c = light.color
        model.setMToonLightColor(SIMD3<Float>(c[0], c[1], c[2]) * light.intensity)
    }

    /// Keeps the top of the model near the top of the frame and scales from the
    /// top-to-hips span. The top comes from the model's bounds, not the head bone, which
    /// sits at the bottom of the head and misses large (chibi) heads.
    private func frame(_ model: VRMEntity) {
        let head = model.humanoid.node(for: .head)?.position(relativeTo: nil) ?? SIMD3<Float>(0, 1.4, 0)
        let hips = model.humanoid.node(for: .hips)?.position(relativeTo: nil) ?? SIMD3<Float>(0, 0.9, 0)
        let top = max(model.visualBounds(relativeTo: nil).max.y, head.y)
        let visibleHeight = max(top - hips.y, 0.1) * 1.2 / max(framing.zoom, 0.1)
        // 5% margin above the top, then the user's offset.
        let target = SIMD3<Float>(
            head.x, top - visibleHeight * 0.45 - framing.offset * visibleHeight, head.z)
        let distance = visibleHeight / 2 / tan(Self.fieldOfViewDegrees / 2 * .pi / 180)
        camera.look(at: target, from: target + model.frontDirection * distance, relativeTo: nil)
    }

    private func renderFrame(deltaTime: TimeInterval) {
        guard !frameInFlight else { return }
        var pixelBuffer: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &pixelBuffer) == kCVReturnSuccess,
              let pixelBuffer,
              let surface = CVPixelBufferGetIOSurface(pixelBuffer)?.takeUnretainedValue() else { return }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
        descriptor.usage = [.renderTarget, .shaderRead, .shaderWrite]
        descriptor.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: descriptor, iosurface: surface, plane: 0) else { return }
        if let backgroundTexture, let commands = commandQueue.makeCommandBuffer(),
           let blit = commands.makeBlitCommandEncoder() {
            blit.copy(from: backgroundTexture, to: texture)
            blit.endEncoding()
            commands.commit()
            // RealityKit renders on its own queue; a 1280x720 copy is well under a millisecond.
            commands.waitUntilCompleted()
        }

        model?.update(deltaTime: deltaTime)
        frameInFlight = true
        let result = unrenderedResult
        unrenderedResult = nil
        // Handed to the completion handler and not touched here afterwards.
        nonisolated(unsafe) let frame = pixelBuffer
        do {
            let output = try RealityRenderer.CameraOutput(.singleProjection(colorTexture: texture))
            try renderer.updateAndRender(deltaTime: deltaTime, cameraOutput: output, onComplete: { [onFrame, weak self] _ in
                onFrame(frame)
                Task { @MainActor in
                    self?.frameInFlight = false
                    if let result { self?.stats.recordLatency(pageMs: result.pageMs, app: .now - result.arrived) }
                }
            })
        } catch {
            frameInFlight = false
            logger.error("render failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// RealityKit writes the background as linear values into the BGRA (non-sRGB) target,
    /// which video apps read as sRGB, so the color is sRGB-encoded once more to come out as given.
    private static func background(red: Float, green: Float, blue: Float) -> CGColor {
        func encode(_ c: Float) -> CGFloat {
            CGFloat(c <= 0.0031308 ? 12.92 * c : 1.055 * pow(c, 1 / 2.4) - 0.055)
        }
        // Tagged Display P3 so RealityKit keeps the numbers (see GLTFOutputColorSpace.sRGB).
        return CGColor(
            colorSpace: CGColorSpace(name: CGColorSpace.displayP3)!,
            components: [encode(red), encode(green), encode(blue), 1])!
    }
}

/// Tracking rate, detection rates, latency and the tracking settings, logged every few seconds.
/// Latency is measured in two parts on their own clocks and added up: the page's
/// (camera frame to result) and the app's (result received to the frame showing it
/// handed to the sink). Results replaced before a frame showed them are not counted.
private struct TrackingStats {
    private var start = ContinuousClock.now
    private var results = 0
    private var face = 0, pose = 0, leftHand = 0, rightHand = 0, leftArm = 0, rightArm = 0
    private var totalsMs: [Double] = []
    private var ranges: [String: [Float]] = [:]

    mutating func record(_ result: HolisticResult, faceMetrics metrics: [String: Float], settings: String) {
        for (name, value) in metrics { ranges[name, default: []].append(value) }
        if let spine = result.pose?.spine {
            ranges["spineYaw", default: []].append(spine.yaw)
            ranges["spineRoll", default: []].append(spine.roll)
        }
        results += 1
        if result.face != nil { face += 1 }
        if result.pose != nil { pose += 1 }
        if result.leftHand != nil { leftHand += 1 }
        if result.rightHand != nil { rightHand += 1 }
        if result.pose?.leftArm != nil { leftArm += 1 }
        if result.pose?.rightArm != nil { rightArm += 1 }
        flushIfDue(settings: settings)
    }

    mutating func recordLatency(pageMs: Double, app: Duration) {
        totalsMs.append(pageMs + Double(app.components.seconds) * 1000 + Double(app.components.attoseconds) / 1e15)
    }

    private mutating func flushIfDue(settings: String) {
        let elapsed = ContinuousClock.now - start
        guard elapsed >= .seconds(5) else { return }
        let rate = String(format: "%.1f", Double(results) / (elapsed / .seconds(1)))
        let detected = [face, pose, leftHand, rightHand, leftArm, rightArm].map { $0 * 100 / results }
        let sorted = totalsMs.sorted()
        let median = sorted.isEmpty ? 0 : Int(sorted[sorted.count / 2])
        let p95 = sorted.isEmpty ? 0 : Int(sorted[sorted.count * 95 / 100])
        // min / median / max of each face metric, to set TrackingApplier's ranges from,
        // and of the spine angles the solver hands the avatar, in radians.
        let metrics = ranges.keys.sorted().map { name in
            let v = ranges[name]!.sorted()
            return String(format: "%@ %.2f/%.2f/%.2f", name, v.first!, v[v.count / 2], v.last!)
        }.joined(separator: ", ")
        logger.info("""
            tracking \(rate, privacy: .public)/s, detected face \(detected[0])% pose \(detected[1])% \
            hand left \(detected[2])% right \(detected[3])% arm left \(detected[4])% right \(detected[5])%, latency median \(median) ms p95 \(p95) ms; \
            \(metrics, privacy: .public); \(settings, privacy: .public)
            """)
        self = TrackingStats()
    }
}

/// VRMKit ignores KHR_materials_emissive_strength, so a material exported as
/// emissiveFactor [1,1,1] with strength 0 (VRM Add-on for Blender) renders solid white.
/// Multiplies the strength into emissiveFactor in the GLB's JSON chunk.
/// Drop this once VRMKit applies the extension itself.
func bakeEmissiveStrength(_ glb: Data) throws -> Data {
    func u32(_ offset: Int) -> Int {
        Int(glb.subdata(in: offset..<offset + 4).withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) })
    }
    // GLB: 12-byte header, then the JSON chunk (length, type, payload), then the rest.
    // Anything else is left for VRMKit to reject with an error instead of trapping here.
    guard glb.count > 20, glb.prefix(4) == Data("glTF".utf8), 20 + u32(12) <= glb.count else { return glb }
    let jsonRange = 20..<20 + u32(12)
    guard var json = try JSONSerialization.jsonObject(with: glb.subdata(in: jsonRange)) as? [String: Any],
          var materials = json["materials"] as? [[String: Any]] else { return glb }
    var changed = false
    for i in materials.indices {
        guard let factor = materials[i]["emissiveFactor"] as? [Double],
              let ext = materials[i]["extensions"] as? [String: Any],
              let strength = (ext["KHR_materials_emissive_strength"] as? [String: Any])?["emissiveStrength"] as? Double
        else { continue }
        materials[i]["emissiveFactor"] = factor.map { $0 * strength }
        changed = true
    }
    guard changed else { return glb }
    json["materials"] = materials
    var newJSON = try JSONSerialization.data(withJSONObject: json)
    newJSON.append(contentsOf: [UInt8](repeating: 0x20, count: (4 - newJSON.count % 4) % 4))

    func le(_ value: Int) -> Data { withUnsafeBytes(of: UInt32(value).littleEndian) { Data($0) } }
    let rest = glb.subdata(in: jsonRange.upperBound..<glb.count)
    var out = glb.subdata(in: 0..<8)  // magic + version
    out += le(12 + 8 + newJSON.count + rest.count)
    out += le(newJSON.count) + glb.subdata(in: 16..<20) + newJSON + rest
    return out
}
