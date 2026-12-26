// swift-tools-version: 6.2

import PackageDescription

let package = Package(
    name: "AlphaNote",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(
            name: "AlphaNote",
            targets: ["AlphaNote"]
        )
    ],
    dependencies: [
        .package(url: "https://github.com/groue/GRDB.swift.git", from: "7.0.0"),
        .package(url: "https://github.com/apple/swift-collections.git", from: "1.1.0"),
        // Distinction des voix (réunions) seulement : ni synthèse vocale, ni binaire précompilé.
        .package(url: "https://github.com/FluidInference/FluidAudio.git", exact: "0.18.8", traits: ["Diarizer"])
    ],
    targets: [
        .executableTarget(
            name: "AlphaNote",
            dependencies: [
                .product(name: "GRDB", package: "GRDB.swift"),
                .product(name: "OrderedCollections", package: "swift-collections"),
                .product(name: "FluidAudio", package: "FluidAudio")
            ],
            path: "Sources/AlphaNote",
            resources: [
                .process("Resources")
            ]
        ),
        .testTarget(
            name: "AlphaNoteTests",
            dependencies: ["AlphaNote"],
            path: "Tests/AlphaNoteTests"
        )
    ],
    swiftLanguageModes: [.v5]
)