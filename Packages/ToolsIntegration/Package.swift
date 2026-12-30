// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "ToolsIntegration",
    platforms: [.macOS(.v26)],
    products: [
        .library(name: "ToolsIntegration", targets: ["ToolsIntegration"]),
    ],
    dependencies: [
        .package(url: "https://github.com/pointfreeco/swift-dependencies", from: "1.15.0"),
        .package(url: "https://github.com/pointfreeco/swift-sharing", from: "2.9.1"),
        .package(path: "../ProcessExecution"),
        .package(path: "../ActivityLog"),
        .package(path: "../KeychainStorage"),
    ],
    targets: [
        .target(
            name: "ToolsIntegration",
            dependencies: [
                .product(name: "Dependencies", package: "swift-dependencies"),
                .product(name: "DependenciesMacros", package: "swift-dependencies"),
                .product(name: "Sharing", package: "swift-sharing"),
                .product(name: "ProcessExecution", package: "ProcessExecution"),
                .product(name: "ActivityLog", package: "ActivityLog"),
                .product(name: "KeychainStorage", package: "KeychainStorage"),
            ]
        ),
        .testTarget(
            name: "ToolsIntegrationTests",
            dependencies: [
                "ToolsIntegration",
                .product(name: "ProcessExecution", package: "ProcessExecution"),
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
