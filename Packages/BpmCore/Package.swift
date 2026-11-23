// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "BpmCore",
    platforms: [.iOS(.v17), .watchOS(.v10), .macOS(.v14)],
    products: [
        .library(name: "BpmCore", targets: ["BpmCore"]),
    ],
    targets: [
        .target(name: "BpmCore"),
        .testTarget(name: "BpmCoreTests", dependencies: ["BpmCore"]),
    ],
    swiftLanguageModes: [.v6]
)
