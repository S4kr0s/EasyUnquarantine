// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "EasyUnquarantine",
    platforms: [.macOS(.v15)],
    dependencies: [
        .package(url: "https://github.com/S4kr0s/EasyKit.git", from: "1.0.0")
    ],
    targets: [
        // Removal, the admin retry, the summary and the policies, without UI. Covered by tests.
        .target(
            name: "UnquarantineCore",
            path: "Sources/UnquarantineCore",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .executableTarget(
            name: "EasyUnquarantine",
            dependencies: [
                "UnquarantineCore",
                .product(name: "EasyKit", package: "EasyKit"),
                .product(name: "EasyUpdater", package: "EasyKit")
            ],
            path: "Sources/EasyUnquarantine",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "UnquarantineCoreTests",
            dependencies: ["UnquarantineCore"],
            path: "Tests/UnquarantineCoreTests",
            exclude: ["Fixtures"],  // read from the package folder, not bundled
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        // App views hosted offscreen (Settings).
        .testTarget(
            name: "EasyUnquarantineTests",
            dependencies: [
                "EasyUnquarantine",
                "UnquarantineCore",
                .product(name: "EasyUpdater", package: "EasyKit")
            ],
            path: "Tests/EasyUnquarantineTests",
            swiftSettings: [.swiftLanguageMode(.v5)]
        )
    ]
)
