// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "AirIsland",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "AirIsland", targets: ["AirIsland"])
    ],
    targets: [
        .executableTarget(
            name: "AirIsland",
            path: "Sources",
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ]
        )
    ]
)
