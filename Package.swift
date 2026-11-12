// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "PixelRemoteControl",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(
            name: "PixelMirrorCore",
            targets: ["PixelMirrorCore"]
        ),
        .executable(
            name: "pixelmirror-cli",
            targets: ["pixelmirror-cli"]
        ),
        .executable(
            name: "PixelMirror",
            targets: ["PixelMirror"]
        )
    ],
    targets: [
        .target(
            name: "PixelMirrorCore",
            path: "Sources/PixelMirrorCore"
        ),
        .executableTarget(
            name: "pixelmirror-cli",
            dependencies: ["PixelMirrorCore", "PixelMirrorMac"],
            path: "Sources/pixelmirror-cli"
        ),
        .target(name: "PixelMirrorMac", dependencies: ["PixelMirrorCore"]),
        .executableTarget(name: "PixelMirror", dependencies: ["PixelMirrorCore", "PixelMirrorMac"]),
        .testTarget(
            name: "PixelMirrorCoreTests",
            dependencies: ["PixelMirrorCore"],
            path: "Tests/PixelMirrorCoreTests"
        ),
        .testTarget(name: "PixelMirrorMacTests", dependencies: ["PixelMirrorCore", "PixelMirrorMac"])
    ]
)
