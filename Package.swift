// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "orvios",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "orvios", targets: ["Orvios"]),
        .library(name: "OrviosCore", targets: ["OrviosCore"])
    ],
    targets: [
        .target(
            name: "OrviosCore",
            path: "Sources/OrviosCore"
        ),
        .executableTarget(
            name: "Orvios",
            dependencies: ["OrviosCore"],
            path: "Sources/Orvios"
        ),
        .testTarget(
            name: "OrviosCoreTests",
            dependencies: ["OrviosCore"],
            path: "Tests/OrviosCoreTests"
        )
    ]
)
