// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "ResearchOS",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "ResearchOS", targets: ["ResearchOS"])
    ],
    targets: [
        .executableTarget(
            name: "ResearchOS",
            path: "Sources/ResearchOS"
        ),
        .testTarget(
            name: "ResearchOSTests",
            dependencies: ["ResearchOS"],
            path: "Tests/ResearchOSTests"
        )
    ]
)
