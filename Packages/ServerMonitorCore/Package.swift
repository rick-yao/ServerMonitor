// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ServerMonitorCore",
    platforms: [
        .macOS(.v15),
        .iOS(.v18)
    ],
    products: [
        .library(
            name: "ServerMonitorCore",
            targets: ["ServerMonitorCore"]
        )
    ],
    targets: [
        .target(
            name: "ServerMonitorCore",
            path: "Sources/ServerMonitorCore",
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        )
    ]
)
