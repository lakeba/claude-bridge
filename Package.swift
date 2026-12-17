// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ClaudeBridge",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "ClaudeBridge", targets: ["ClaudeBridge"]),
        .library(name: "BridgeCore", targets: ["BridgeCore"]),
    ],
    targets: [
        .target(
            name: "BridgeCore",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .executableTarget(
            name: "ClaudeBridge",
            dependencies: ["BridgeCore"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "BridgeCoreTests",
            dependencies: ["BridgeCore"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
