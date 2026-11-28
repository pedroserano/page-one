// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "PageOneCore",
    platforms: [.iOS(.v18), .macOS(.v15)],
    products: [
        .library(name: "PageOneCore", targets: ["PageOneCore"]),
        .library(name: "PageOneTools", targets: ["PageOneTools"]),
        .executable(name: "pageone", targets: ["pageone"])
    ],
    targets: [
        .target(name: "PageOneCore"),
        // Journal operations shared by the CLI and the MCP server.
        .target(name: "PageOneTools", dependencies: ["PageOneCore"]),
        .executableTarget(name: "pageone", dependencies: ["PageOneTools"]),
        .testTarget(name: "PageOneCoreTests", dependencies: ["PageOneCore", "PageOneTools"])
    ]
)
