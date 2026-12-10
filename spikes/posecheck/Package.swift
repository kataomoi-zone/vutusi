// swift-tools-version:6.0
import PackageDescription
import Foundation

// XcodeGen, shader sync and this standalone harness must resolve the same MToon layout.
struct Pin: Decodable { let url, revision: String }
let spec = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../Vendor/vrmkit-package.json")
let pins = try JSONDecoder().decode([String: [String: Pin]].self, from: Data(contentsOf: spec))
let vrm = pins["packages"]!["VRMKit"]!

let package = Package(
    name: "posecheck",
    platforms: [.macOS(.v15)],
    dependencies: [
        .package(url: vrm.url, revision: vrm.revision),
    ],
    targets: [
        // The tracking sources are shared with the app through symlinks into Sources/App/Tracking.
        .executableTarget(
            name: "posecheck",
            dependencies: [.product(name: "VRMRealityKit", package: "VRMKit")]
        ),
    ]
)
