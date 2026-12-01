// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "WhistleMeet",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "WhistleMeet",
            path: "Sources/WhistleMeet",
            linkerSettings: [
                .linkedFramework("ScreenCaptureKit"),
                .linkedFramework("AVFoundation"),
            ]
        )
    ]
)
