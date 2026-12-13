// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "ScreenshotStudio",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "StudioCore"),
        .executableTarget(
            name: "ScreenshotStudio",
            dependencies: ["StudioCore"],
            linkerSettings: [.linkedFramework("Carbon"), .linkedFramework("ScreenCaptureKit")]
        ),
        .testTarget(name: "StudioCoreTests", dependencies: ["StudioCore"]),
    ]
)
