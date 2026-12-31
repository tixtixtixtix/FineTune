// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "AdvancedAudioControlTests",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(path: "../..")
    ],
    targets: [
        .testTarget(
            name: "AdvancedAudioControlTests",
            dependencies: [
                .product(name: "AdvancedAudioControl", package: "advanced-audio-control")
            ]
        )
    ]
)
