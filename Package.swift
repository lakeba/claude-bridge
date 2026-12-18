// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ClaudeBridge",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "ClaudeBridge", targets: ["ClaudeBridge"]),
        .library(name: "BridgeCore", targets: ["BridgeCore"]),
    ],
    dependencies: [
        .package(url: "https://github.com/sparkle-project/Sparkle", from: "2.11.0"),
    ],
    targets: [
        .target(
            name: "BridgeCore",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .executableTarget(
            name: "ClaudeBridge",
            dependencies: ["BridgeCore", .product(name: "Sparkle", package: "Sparkle")],
            swiftSettings: [.swiftLanguageMode(.v5)],
            // Sparkle.framework is copied into Contents/Frameworks by scripts/build-app.sh.
            linkerSettings: [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])]
        ),
        .testTarget(name: "ClaudeBridgeTests", dependencies: ["ClaudeBridge", "BridgeCore"]),
        .testTarget(
            name: "BridgeCoreTests",
            dependencies: ["BridgeCore"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
