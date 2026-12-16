// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ZTEBar",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "ZTEBar", targets: ["ZTEBar"])
    ],
    targets: [
        .executableTarget(
            name: "ZTEBar",
            path: "Sources/ZTEBar"
        ),
        .testTarget(
            name: "ZTEBarTests",
            dependencies: ["ZTEBar"],
            path: "Tests/ZTEBarTests"
        )
    ]
)
