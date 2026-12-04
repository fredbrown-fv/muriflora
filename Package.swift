// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Muriflora",
    platforms: [.macOS(.v26)],
    products: [
        .executable(name: "MurifloraCLI", targets: ["MurifloraCLI"]),
        .executable(name: "MurifloraApp", targets: ["MurifloraApp"]),
    ],
    targets: [
        .target(
            name: "MurifloraKit",
            path: "Sources/MurifloraKit",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .executableTarget(
            name: "MurifloraCLI",
            dependencies: ["MurifloraKit"],
            path: "Sources/MurifloraCLI",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .executableTarget(
            name: "MurifloraApp",
            dependencies: ["MurifloraKit"],
            path: "Sources/MurifloraApp",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
