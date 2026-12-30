// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "YuriEQ",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .executable(name: "yurieq", targets: ["YuriEQ"])
    ],
    dependencies: [],
    targets: [
        .target(
            name: "CLockFreeAtomics",
            path: "CLockFreeAtomics",
            publicHeadersPath: "include"
        ),
        .executableTarget(
            name: "YuriEQ",
            dependencies: ["CLockFreeAtomics"],
            path: "Sources"
        ),
        .testTarget(
            name: "YuriEQTests",
            dependencies: ["YuriEQ"],
            path: "Tests/YuriEQTests"
        )
    ]
)
