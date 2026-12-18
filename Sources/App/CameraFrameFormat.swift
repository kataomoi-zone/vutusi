import CoreGraphics
import Foundation
import Metal

enum CameraFrameFormat {
    // Camera clients read the BGRA bytes as sRGB, while RealityKit supplies linear light.
    // Unencoded (`srgb` false), the frame keeps RealityKit's values as they are: darker
    // midtones with more contrast, Vutusi's look before it matched animovi.
    static func descriptor(width: Int, height: Int, srgb: Bool = true) -> MTLTextureDescriptor {
        .texture2DDescriptor(pixelFormat: srgb ? .bgra8Unorm_srgb : .bgra8Unorm, width: width, height: height, mipmapped: false)
    }

    static func background(red: Float, green: Float, blue: Float, srgb: Bool = true) -> CGColor {
        // An unencoded target stores the numbers as they are, so the color is encoded here instead.
        func value(_ c: Float) -> CGFloat {
            srgb ? CGFloat(c) : CGFloat(c <= 0.0031308 ? 12.92 * c : 1.055 * pow(c, 1 / 2.4) - 0.055)
        }
        // Tagged Display P3 so RealityKit keeps the numbers (see GLTFOutputColorSpace.sRGB).
        return CGColor(
            colorSpace: CGColorSpace(name: CGColorSpace.displayP3)!,
            components: [value(red), value(green), value(blue), 1])!
    }
}
