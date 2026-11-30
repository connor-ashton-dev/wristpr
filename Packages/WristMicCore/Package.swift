// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "WristMicCore",
    platforms: [.macOS(.v14), .watchOS(.v10)],
    products: [.library(name: "WristMicCore", targets: ["WristMicCore"])],
    targets: [
        .target(name: "WristMicCore"),
        .testTarget(name: "WristMicCoreTests", dependencies: ["WristMicCore"]),
    ]
)
