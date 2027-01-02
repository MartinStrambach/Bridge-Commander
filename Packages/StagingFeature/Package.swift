// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "StagingFeature",
    platforms: [.macOS(.v26)],
    products: [
        .library(name: "StagingFeature", targets: ["StagingFeature"]),
    ],
    dependencies: [
        .package(url: "https://github.com/pointfreeco/swift-composable-architecture.git", from: "1.27.1", traits: ["ComposableArchitecture2Deprecations", "ComposableArchitecture2DeprecationOverloads"]),
        .package(path: "../GitCore"),
        .package(path: "../GitHosting"),
        .package(path: "../AppUI"),
        .package(path: "../DiffModelMapping"),
        .package(path: "../AppSettings"),
        .package(path: "../ToolsIntegration"),
    ],
    targets: [
        .target(
            name: "StagingFeature",
            dependencies: [
                .product(name: "ComposableArchitecture", package: "swift-composable-architecture"),
                .product(name: "GitCore", package: "GitCore"),
                .product(name: "GitHosting", package: "GitHosting"),
                .product(name: "AppUI", package: "AppUI"),
                .product(name: "DiffModelMapping", package: "DiffModelMapping"),
                .product(name: "AppSettings", package: "AppSettings"),
                .product(name: "ToolsIntegration", package: "ToolsIntegration"),
            ]
        ),
        .testTarget(
            name: "StagingFeatureTests",
            dependencies: [
                "StagingFeature",
                .product(name: "ComposableArchitecture", package: "swift-composable-architecture"),
                .product(name: "GitCore", package: "GitCore"),
                .product(name: "GitHosting", package: "GitHosting"),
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
