// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "GitGraphFeature",
    platforms: [.macOS(.v26)],
    products: [
        .library(name: "GitGraphFeature", targets: ["GitGraphFeature"]),
    ],
    dependencies: [
        .package(url: "https://github.com/pointfreeco/swift-composable-architecture.git", from: "1.26.1", traits: ["ComposableArchitecture2Deprecations", "ComposableArchitecture2DeprecationOverloads"]),
        .package(url: "https://github.com/pointfreeco/swift-sharing", from: "2.9.1"),
        .package(path: "../GitCore"),
        .package(path: "../AppUI"),
        .package(path: "../DiffModelMapping"),
    ],
    targets: [
        .target(
            name: "GitGraphFeature",
            dependencies: [
                .product(name: "ComposableArchitecture", package: "swift-composable-architecture"),
                .product(name: "Sharing", package: "swift-sharing"),
                .product(name: "GitCore", package: "GitCore"),
                .product(name: "AppUI", package: "AppUI"),
                .product(name: "DiffModelMapping", package: "DiffModelMapping"),
            ]
        ),
        .testTarget(
            name: "GitGraphFeatureTests",
            dependencies: [
                "GitGraphFeature",
                .product(name: "ComposableArchitecture", package: "swift-composable-architecture"),
                .product(name: "GitCore", package: "GitCore"),
                .product(name: "AppUI", package: "AppUI"),
                .product(name: "DiffModelMapping", package: "DiffModelMapping"),
            ]
        ),
    ]
)

for target in package.targets {
    target.swiftSettings = (target.swiftSettings ?? []) + [
        .treatAllWarnings(as: .error),
        .enableUpcomingFeature("MemberImportVisibility"),
    ]
}
