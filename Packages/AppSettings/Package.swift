// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "AppSettings",
    platforms: [.macOS(.v26)],
    products: [
        .library(name: "AppSettings", targets: ["AppSettings"]),
    ],
    dependencies: [
        .package(url: "https://github.com/pointfreeco/swift-dependencies", from: "1.15.0"),
        .package(url: "https://github.com/pointfreeco/swift-identified-collections", from: "1.1.1"),
        .package(url: "https://github.com/pointfreeco/swift-sharing", from: "2.9.1"),
        .package(path: "../ToolsIntegration"),
        .package(path: "../AppUI"),
        .package(path: "../ClaudeCode"),
        .package(path: "../ActivityLog"),
    ],
    targets: [
        .target(
            name: "AppSettings",
            dependencies: [
                .product(name: "IdentifiedCollections", package: "swift-identified-collections"),
                .product(name: "Sharing", package: "swift-sharing"),
                .product(name: "ToolsIntegration", package: "ToolsIntegration"),
                .product(name: "AppUI", package: "AppUI"),
                .product(name: "ClaudeCode", package: "ClaudeCode"),
                .product(name: "ActivityLog", package: "ActivityLog"),
            ]
        ),
        .testTarget(
            name: "AppSettingsTests",
            dependencies: [
                "AppSettings",
                .product(name: "Dependencies", package: "swift-dependencies"),
                .product(name: "IdentifiedCollections", package: "swift-identified-collections"),
                .product(name: "AppUI", package: "AppUI"),
                .product(name: "ToolsIntegration", package: "ToolsIntegration"),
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
