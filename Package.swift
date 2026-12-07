// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "MacWiFiSigner",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "MacWiFiSigner",
            path: "Sources/MacWiFiSigner",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        // Run with Tests/run-unit.sh (or `swift test`).
        .testTarget(
            name: "MacWiFiSignerTests",
            dependencies: ["MacWiFiSigner"],
            path: "Tests/MacWiFiSignerTests",
            swiftSettings: [.swiftLanguageMode(.v5)]
        )
    ]
)
