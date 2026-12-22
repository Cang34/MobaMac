// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MobaMac",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "MobaMacCore", targets: ["MobaMacCore"]),
        .executable(name: "MobaMac", targets: ["MobaMac"])
    ],
    dependencies: [
        .package(url: "https://github.com/migueldeicaza/SwiftTerm.git", "1.18.0"..<"1.99.0")
    ],
    targets: [
        .target(
            name: "MobaMacCore",
            dependencies: [],
            path: "Sources/MobaMacCore",
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        .executableTarget(
            name: "MobaMac",
            dependencies: [
                "MobaMacCore",
                .product(name: "SwiftTerm", package: "SwiftTerm")
            ],
            path: "Sources/MobaMac",
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        .testTarget(
            name: "MobaMacTests",
            dependencies: ["MobaMacCore", "MobaMac"],
            path: "Tests/MobaMacTests",
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        )
    ]
)
