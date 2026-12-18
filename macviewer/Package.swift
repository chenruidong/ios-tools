// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "MacViewerCore",
    platforms: [
        .iOS(.v17),
        .macOS(.v14)
    ],
    products: [
        .library(name: "RFBCore", targets: ["RFBCore"])
    ],
    targets: [
        .target(
            name: "RFBCore",
            path: "Sources/RFBCore",
            linkerSettings: [
                .linkedLibrary("z")
            ]
        ),
        .testTarget(
            name: "RFBCoreTests",
            dependencies: ["RFBCore"],
            path: "Tests/RFBCoreTests"
        )
    ]
)
