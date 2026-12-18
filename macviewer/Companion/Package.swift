// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "MacViewerCompanion",
    platforms: [
        .macOS(.v14)
    ],
    dependencies: [
        .package(path: "..")
    ],
    targets: [
        .executableTarget(
            name: "MacViewerCompanion",
            dependencies: [
                .product(name: "RFBCore", package: "macviewer")
            ],
            path: "Sources/MacViewerCompanion"
        )
    ]
)
