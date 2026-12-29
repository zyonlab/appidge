// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "traffic-bench",
    platforms: [.macOS(.v15)],
    dependencies: [
        .package(path: "../../Packages/AppFeature"), .package(path: "../../Packages/Core"),
        .package(path: "../../Packages/EngineKit"), .package(path: "../../Packages/IPCContract")
    ],
    targets: [.executableTarget(name: "traffic-bench", dependencies: ["AppFeature", "Core", "EngineKit", "IPCContract"])]
)
