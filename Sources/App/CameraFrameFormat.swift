import CoreGraphics
import Metal

enum CameraFrameFormat {
    // Camera clients read the BGRA bytes as sRGB, while RealityKit supplies linear light.
    static func descriptor(width: Int, height: Int) -> MTLTextureDescriptor {
        .texture2DDescriptor(pixelFormat: .bgra8Unorm_srgb, width: width, height: height, mipmapped: false)
    }

    static func background(red: Float, green: Float, blue: Float) -> CGColor {
        // Tagged Display P3 so RealityKit keeps the numbers (see GLTFOutputColorSpace.sRGB).
        return CGColor(
            colorSpace: CGColorSpace(name: CGColorSpace.displayP3)!,
            components: [CGFloat(red), CGFloat(green), CGFloat(blue), 1])!
    }
}
