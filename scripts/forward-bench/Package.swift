// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "forward-bench",
    platforms: [.macOS(.v15)],
    dependencies: [.package(path: "../../Packages/EngineKit"), .package(path: "../../Packages/IPCContract")],
    targets: [.executableTarget(name: "forward-bench", dependencies: ["EngineKit", "IPCContract"])]
)
