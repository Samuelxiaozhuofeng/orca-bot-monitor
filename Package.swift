// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "OrcaBotMonitor",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "OrcaMonitorCore"),
        .executableTarget(name: "OrcaBotMonitor", dependencies: ["OrcaMonitorCore"]),
        .testTarget(
            name: "OrcaMonitorCoreTests",
            dependencies: ["OrcaMonitorCore"],
            resources: [.copy("Fixtures")]
        ),
        .testTarget(name: "OrcaBotMonitorTests", dependencies: ["OrcaBotMonitor"]),
    ],
    swiftLanguageModes: [.v5]
)
