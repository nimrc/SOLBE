// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "LANMCPServer",
    platforms: [.iOS(.v18), .macOS(.v15)],
    products: [.library(name: "LANMCPServer", targets: ["LANMCPServer"])],
    dependencies: [
        .package(url: "https://github.com/modelcontextprotocol/swift-sdk.git", from: "1.0.0"),
        .package(url: "https://github.com/swhitty/FlyingFox.git", .upToNextMinor(from: "0.29.0")),
    ],
    targets: [
        .target(name: "LANMCPServer", dependencies: [
            .product(name: "MCP", package: "swift-sdk"),
            .product(name: "FlyingFox", package: "FlyingFox"),
        ]),
        .testTarget(name: "LANMCPServerTests", dependencies: ["LANMCPServer"]),
    ]
)
