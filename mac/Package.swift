// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "Oduo",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "Oduo",
            path: "Sources/Oduo",
            linkerSettings: [
                .linkedFramework("ScreenCaptureKit"),
                .linkedFramework("AVFoundation"),
            ]
        )
    ]
)
