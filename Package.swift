// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "CodexLiveView",
    platforms: [.macOS(.v13)],
    products: [.executable(name: "CodexLiveView", targets: ["CodexLiveView"])],
    targets: [
        .target(name: "LiveCore", linkerSettings: [.linkedLibrary("sqlite3")]),
        .executableTarget(name: "CodexLiveView", dependencies: ["LiveCore"]),
        .testTarget(name: "LiveCoreTests", dependencies: ["LiveCore"])
    ]
)
