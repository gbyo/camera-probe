// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "CameraProbeKit",
    platforms: [.macOS(.v26)],
    products: [.library(name: "CameraProbeKit", targets: ["CameraProbeKit"])],
    targets: [
        .target(name: "CameraProbeKit"),
        .testTarget(name: "CameraProbeKitTests", dependencies: ["CameraProbeKit"]),
    ]
)
