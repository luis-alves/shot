// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Shot",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "ShotCore", targets: ["ShotCore"]),
        .executable(name: "Shot", targets: ["Shot"])
    ],
    targets: [
        .target(
            name: "ShotCore",
            path: "Sources/ShotCore"
        ),
        .executableTarget(
            name: "Shot",
            dependencies: ["ShotCore"],
            path: "Sources/Shot",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("ScreenCaptureKit"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("Carbon"),
                .linkedFramework("UniformTypeIdentifiers")
            ]
        ),
        .executableTarget(
            name: "ShotCoreTests",
            dependencies: ["ShotCore"],
            path: "Tests/ShotCoreTests"
        )
    ]
)
