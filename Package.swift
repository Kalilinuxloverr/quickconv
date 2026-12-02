// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "QuickConv",
    platforms: [.macOS(.v14)], // Liquid Glass from macOS 26 on, frosted glass before
    targets: [
        .target(name: "QuickConvCore"),
        .executableTarget(name: "QuickConv", dependencies: ["QuickConvCore"]),
        .testTarget(name: "QuickConvCoreTests", dependencies: ["QuickConvCore"]),
    ],
    swiftLanguageModes: [.v5]
)
