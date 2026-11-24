// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "PageOneCore",
    platforms: [.iOS(.v18), .macOS(.v15)],
    products: [
        .library(name: "PageOneCore", targets: ["PageOneCore"])
    ],
    targets: [
        .target(name: "PageOneCore"),
        .testTarget(name: "PageOneCoreTests", dependencies: ["PageOneCore"])
    ]
)
