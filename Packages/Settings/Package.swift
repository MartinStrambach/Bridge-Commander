// swift-tools-version: 6.2
import PackageDescription

// The app's settings as values and `@Shared` keys, read by every feature. The Settings screen
// (reducer, view, backup) is the SettingsFeature package, which only the app target uses.
let package = Package(
    name: "Settings",
    platforms: [.macOS(.v26)],
    products: [
        .library(name: "Settings", targets: ["Settings"]),
    ],
    dependencies: [
        .package(url: "https://github.com/pointfreeco/swift-sharing", from: "2.9.1"),
        .package(path: "../ToolsIntegration"),
        .package(path: "../AppUI"),
        .package(path: "../ActivityLog"),
    ],
    targets: [
        .target(
            name: "Settings",
            dependencies: [
                .product(name: "Sharing", package: "swift-sharing"),
                .product(name: "ToolsIntegration", package: "ToolsIntegration"),
                .product(name: "AppUI", package: "AppUI"),
                .product(name: "ActivityLog", package: "ActivityLog"),
            ]
        ),
        .testTarget(
            name: "SettingsTests",
            dependencies: [
                "Settings",
                .product(name: "ToolsIntegration", package: "ToolsIntegration"),
                .product(name: "AppUI", package: "AppUI"),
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
