import Foundation
import Metal
import Testing

@Test func frameEncodesLinearLightAsSRGB() {
    let texture = CameraFrameFormat.descriptor(width: 1280, height: 720)
    #expect(texture.pixelFormat == .bgra8Unorm_srgb)
    let background = CameraFrameFormat.background(red: 0.25, green: 0.5, blue: 0.75)
    #expect(background.components == [0.25, 0.5, 0.75, 1])
}
