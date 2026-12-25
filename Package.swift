// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "messwift",
    platforms: [
        .macOS(.v13),
    ],
    products: [
        .library(name: "MesswiftCore", targets: ["MesswiftCore"]),
        .executable(name: "messwift", targets: ["messwift"]),
    ],
    dependencies: [
        .package(url: "https://github.com/swiftlang/swift-syntax.git", from: "600.0.1"),
    ],
    targets: [
        .target(
            name: "MesswiftCore",
            dependencies: [
                .product(name: "SwiftSyntax", package: "swift-syntax"),
                .product(name: "SwiftParser", package: "swift-syntax"),
                .product(name: "SwiftParserDiagnostics", package: "swift-syntax"),
                .product(name: "SwiftDiagnostics", package: "swift-syntax"),
            ]
        ),
        .executableTarget(
            name: "messwift",
            dependencies: ["MesswiftCore"]
        ),
        .testTarget(
            name: "MesswiftCoreTests",
            dependencies: ["MesswiftCore"],
            exclude: ["TestData"]
        ),
    ]
)
