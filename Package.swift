// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "QuickReel",
    platforms: [.macOS(.v15)],
    products: [
        .executable(name: "QuickReel", targets: ["QuickReel"]),
        .executable(name: "SelfTest", targets: ["SelfTest"]),
    ],
    targets: [
        .target(name: "QuickReelCore"),
        .executableTarget(name: "QuickReel", dependencies: ["QuickReelCore"]),
        .executableTarget(name: "SelfTest", dependencies: ["QuickReelCore"]),
    ],
    swiftLanguageModes: [.v5]
)
