// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "orvios",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "orvios", targets: ["Orvios"]),
        .executable(name: "orvios-smc", targets: ["OrviosSMC"]),
        .executable(name: "OrviosFotMobWidget", targets: ["OrviosFotMobWidget"]),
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
        .executableTarget(
            name: "OrviosSMC",
            dependencies: ["OrviosCore"],
            path: "Sources/OrviosSMC"
        ),
        .executableTarget(
            name: "OrviosFotMobWidget",
            dependencies: ["OrviosCore"],
            path: "Sources/OrviosFotMobWidget"
        ),
        .testTarget(
            name: "OrviosCoreTests",
            dependencies: ["OrviosCore"],
            path: "Tests/OrviosCoreTests"
        )
    ]
)
