// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "PortRadar",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "PortRadarCore"),
        .executableTarget(name: "PortRadar", dependencies: ["PortRadarCore"]),
        .testTarget(name: "PortRadarCoreTests", dependencies: ["PortRadarCore"]),
    ]
)
